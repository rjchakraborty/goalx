"""Apple Silicon MPS dual-head trainer for GoalX On-Device Sara (`goalx-sara-nlu-v1`).

Jointly optimizes:
  1. 20-class intent/tool classification (CrossEntropyLoss with label smoothing)
  2. Symmetric 384-d semantic KB retrieval (InfoNCE / contrastive loss with hard negatives)
"""

from __future__ import annotations

import argparse
import json
import math
import random
import time
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F
from torch.utils.data import DataLoader, Dataset
from transformers import AutoTokenizer

from schema import (
    DEFAULT_BASE_MODEL,
    INTENT_LABELS,
    INTENT_TO_ID,
    MAX_SEQ_LEN,
    MODEL_ID,
    DualHeadSaraNluModel,
    SaraWordPieceTokenizer,
    format_kb_node_text,
)

TRAINER_DIR = Path(__file__).resolve().parent
REPO_ROOT = Path(__file__).resolve().parents[2]
DATA_DIR = TRAINER_DIR / "data"
CHECKPOINT_DIR = TRAINER_DIR / "checkpoints" / f"{MODEL_ID}-best"
SEED_KB_PATH = REPO_ROOT / "tool" / "sara_kb" / "sources" / "seed_indian_finance.json"
EXTENDED_KB_PATH = (
    REPO_ROOT / "tool" / "sara_kb" / "sources" / "extended_indian_finance.json"
)


class SaraMultiTaskDataset(Dataset):
    def __init__(
        self, jsonl_path: Path, tokenizer: SaraWordPieceTokenizer
    ) -> None:
        self.rows: List[dict] = []
        self.q_ids: List[List[int]] = []
        self.doc_cache: Dict[str, List[int]] = {}
        with open(jsonl_path, "r", encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                row = json.loads(line)
                self.rows.append(row)
                ids, _ = tokenizer.encode(row["text"], pad_to_max=False)
                self.q_ids.append(ids)
                pos_t = row.get("positive_text")
                if pos_t and pos_t not in self.doc_cache:
                    d_ids, _ = tokenizer.encode(pos_t, pad_to_max=False)
                    self.doc_cache[pos_t] = d_ids
                for neg_t in row.get("hard_negative_texts") or []:
                    if neg_t and neg_t not in self.doc_cache:
                        n_ids, _ = tokenizer.encode(neg_t, pad_to_max=False)
                        self.doc_cache[neg_t] = n_ids

    def __len__(self) -> int:
        return len(self.rows)

    def __getitem__(self, idx: int) -> Tuple[dict, List[int]]:
        return self.rows[idx], self.q_ids[idx]


def load_all_kb_nodes() -> List[dict]:
    by_id: Dict[str, dict] = {}
    for path in (SEED_KB_PATH, EXTENDED_KB_PATH):
        if path.exists():
            raw = json.loads(path.read_text(encoding="utf-8"))
            for node in raw.get("nodes", []):
                nid = str(node.get("nodeId", "")).strip()
                if nid:
                    by_id[nid] = node
    return list(by_id.values())


def _pad_id_lists(id_lists: List[List[int]], pad_id: int) -> Tuple[torch.Tensor, torch.Tensor]:
    max_len = max((len(x) for x in id_lists), default=2)
    ids = torch.full((len(id_lists), max_len), pad_id, dtype=torch.long)
    mask = torch.zeros((len(id_lists), max_len), dtype=torch.long)
    for i, seq in enumerate(id_lists):
        n = len(seq)
        ids[i, :n] = torch.tensor(seq, dtype=torch.long)
        mask[i, :n] = 1
    return ids, mask


def make_collate_fn(tokenizer: SaraWordPieceTokenizer, doc_cache: Dict[str, List[int]]):
    pad_id = tokenizer.pad_id

    def collate(batch: List[Tuple[dict, List[int]]]) -> dict:
        rows = [item[0] for item in batch]
        q_lists = [item[1] for item in batch]
        q_ids, q_mask = _pad_id_lists(q_lists, pad_id)
        labels = torch.tensor(
            [INTENT_TO_ID[r["intent"]] for r in rows], dtype=torch.long
        )

        pos_indices: List[int] = []
        pos_doc_lists: List[List[int]] = []
        hard_neg_lists: List[List[int]] = []
        seen_docs: set[str] = set()

        for i, r in enumerate(rows):
            pos_t = r.get("positive_text")
            if pos_t:
                pos_indices.append(i)
                pos_doc_lists.append(doc_cache[pos_t])
                seen_docs.add(pos_t)

        for i in pos_indices:
            for neg in rows[i].get("hard_negative_texts") or []:
                if neg and neg not in seen_docs and neg in doc_cache:
                    hard_neg_lists.append(doc_cache[neg])
                    seen_docs.add(neg)

        doc_ids_t: Optional[torch.Tensor] = None
        doc_mask_t: Optional[torch.Tensor] = None
        if pos_doc_lists:
            all_doc_lists = pos_doc_lists + hard_neg_lists[: min(4, len(hard_neg_lists))]
            doc_ids_t, doc_mask_t = _pad_id_lists(all_doc_lists, pad_id)

        return {
            "q_input_ids": q_ids,
            "q_attention_mask": q_mask,
            "labels": labels,
            "pos_indices": pos_indices,
            "doc_input_ids": doc_ids_t,
            "doc_attention_mask": doc_mask_t,
        }

    return collate


@torch.no_grad()
def evaluate_validation(
    model: DualHeadSaraNluModel,
    val_loader: DataLoader,
    kb_nodes: List[dict],
    tokenizer: SaraWordPieceTokenizer,
    device: torch.device,
) -> Tuple[float, float]:
    model.eval()
    correct = 0
    total = 0

    kb_ids = [n["nodeId"] for n in kb_nodes]
    kb_id_to_idx = {nid: i for i, nid in enumerate(kb_ids)}
    kb_texts = [format_kb_node_text(n) for n in kb_nodes]

    # Encode all KB nodes once
    kb_embs_list: List[torch.Tensor] = []
    for i in range(0, len(kb_texts), 64):
        enc = tokenizer.encode_batch(kb_texts[i : i + 64], pad_to_max=False)
        with torch.autocast("mps", dtype=torch.bfloat16):
            emb, _ = model(
                torch.from_numpy(enc.input_ids).to(device),
                torch.from_numpy(enc.attention_mask).to(device),
            )
        kb_embs_list.append(emb.float().cpu())
    kb_matrix = torch.cat(kb_embs_list, dim=0)  # [N_kb, 384]

    ret_hits = 0
    ret_total = 0

    # Track positive_node_id for validation rows via batch metadata
    val_rows = val_loader.dataset.rows  # type: ignore[attr-defined]
    offset = 0

    for batch in val_loader:
        q_ids = batch["q_input_ids"].to(device)
        q_mask = batch["q_attention_mask"].to(device)
        labels = batch["labels"]
        bsz = labels.size(0)

        with torch.autocast("mps", dtype=torch.bfloat16):
            q_emb, logits = model(q_ids, q_mask)
        preds = torch.argmax(logits.float(), dim=-1).cpu()
        correct += int((preds == labels).sum().item())
        total += bsz

        q_emb_cpu = q_emb.float().cpu()
        for j in range(bsz):
            row = val_rows[offset + j]
            target_nid = row.get("positive_node_id")
            if target_nid and target_nid in kb_id_to_idx:
                sims = torch.matmul(kb_matrix, q_emb_cpu[j])
                top5 = torch.topk(sims, k=min(5, len(kb_ids))).indices.tolist()
                if kb_id_to_idx[target_nid] in top5:
                    ret_hits += 1
                ret_total += 1
        offset += bsz

    intent_acc = correct / max(1, total)
    recall_at_5 = ret_hits / max(1, ret_total)
    return intent_acc, recall_at_5


def train(
    base_model: str = DEFAULT_BASE_MODEL,
    epochs: int = 4,
    batch_size: int = 64,
    lr_encoder: float = 3e-5,
    lr_head: float = 2e-4,
    retrieval_weight: float = 0.75,
    temperature: float = 0.05,
    seed: int = 42,
    checkpoint_dir: Path = CHECKPOINT_DIR,
    resume_checkpoint: Optional[Path] = None,
) -> None:
    random.seed(seed)
    np.random.seed(seed)
    torch.manual_seed(seed)

    if not torch.backends.mps.is_available():
        raise RuntimeError("PyTorch MPS backend is required on this Mac mini M4.")
    device = torch.device("mps")
    print(f"Using device: {device} (MPS available={torch.backends.mps.is_available()})")

    hf_tokenizer = AutoTokenizer.from_pretrained(base_model)
    base_vocab = hf_tokenizer.get_vocab()
    tokenizer = SaraWordPieceTokenizer(vocab=base_vocab, max_seq_len=MAX_SEQ_LEN)

    train_ds = SaraMultiTaskDataset(DATA_DIR / "train.jsonl", tokenizer)
    val_ds = SaraMultiTaskDataset(DATA_DIR / "val.jsonl", tokenizer)
    kb_nodes = load_all_kb_nodes()
    if not kb_nodes:
        raise RuntimeError(f"No KB nodes loaded from {SEED_KB_PATH}")

    train_loader = DataLoader(
        train_ds,
        batch_size=batch_size,
        shuffle=True,
        collate_fn=make_collate_fn(tokenizer, train_ds.doc_cache),
        drop_last=False,
    )
    val_loader = DataLoader(
        val_ds,
        batch_size=batch_size,
        shuffle=False,
        collate_fn=make_collate_fn(tokenizer, val_ds.doc_cache),
        drop_last=False,
    )

    if resume_checkpoint is not None and (resume_checkpoint / "encoder").exists():
        print(f"Resuming from checkpoint: {resume_checkpoint}")
        model = DualHeadSaraNluModel.from_pretrained_base(
            base_model_name=str(resume_checkpoint / "encoder"),
            num_intents=len(INTENT_LABELS),
            dropout_prob=0.15,
        )
        model.intent_classifier.load_state_dict(
            torch.load(resume_checkpoint / "intent_classifier.pt", map_location="cpu")
        )
        model = model.to(device)
    else:
        model = DualHeadSaraNluModel.from_pretrained_base(
            base_model_name=base_model,
            num_intents=len(INTENT_LABELS),
            dropout_prob=0.15,
        ).to(device)

    optimizer = torch.optim.AdamW(
        [
            {"params": model.encoder.parameters(), "lr": lr_encoder, "weight_decay": 0.01},
            {
                "params": model.intent_classifier.parameters(),
                "lr": lr_head,
                "weight_decay": 0.01,
            },
        ]
    )
    total_steps = epochs * len(train_loader)
    warmup_steps = max(1, int(0.10 * total_steps))

    def lr_lambda(step: int) -> float:
        if step < warmup_steps:
            return float(step + 1) / float(warmup_steps)
        progress = float(step - warmup_steps) / float(max(1, total_steps - warmup_steps))
        return max(0.05, 0.5 * (1.0 + math.cos(math.pi * progress)))

    scheduler = torch.optim.lr_scheduler.LambdaLR(optimizer, lr_lambda=lr_lambda)
    ce_loss_fn = nn.CrossEntropyLoss(label_smoothing=0.05)

    best_score = -1.0
    checkpoint_dir.mkdir(parents=True, exist_ok=True)

    for epoch in range(1, epochs + 1):
        model.train()
        t0 = time.time()
        running_loss = 0.0
        running_intent_loss = 0.0
        running_ret_loss = 0.0
        steps = 0

        for step_idx, batch in enumerate(train_loader, start=1):
            optimizer.zero_grad()
            q_ids = batch["q_input_ids"].to(device)
            q_mask = batch["q_attention_mask"].to(device)
            labels = batch["labels"].to(device)

            with torch.autocast("mps", dtype=torch.bfloat16):
                q_emb, intent_logits = model(q_ids, q_mask)
            loss_intent = ce_loss_fn(intent_logits.float(), labels)

            loss_ret = torch.tensor(0.0, device=device)
            pos_indices = batch["pos_indices"]
            if pos_indices and batch["doc_input_ids"] is not None:
                d_ids = batch["doc_input_ids"].to(device)
                d_mask = batch["doc_attention_mask"].to(device)
                with torch.autocast("mps", dtype=torch.bfloat16):
                    d_emb, _ = model(d_ids, d_mask)

                q_pos_emb = q_emb[pos_indices].float()  # [P, 384]
                # Cosine similarity scaled by 1/temperature against [P positives + hard negs]
                logits_ret = torch.matmul(q_pos_emb, d_emb.float().T) / temperature
                targets_ret = torch.arange(len(pos_indices), device=device)
                loss_ret = F.cross_entropy(logits_ret, targets_ret)

            loss = loss_intent + retrieval_weight * loss_ret
            loss.backward()
            torch.nn.utils.clip_grad_norm_(model.parameters(), max_norm=1.0)
            optimizer.step()
            scheduler.step()

            running_loss += float(loss.item())
            running_intent_loss += float(loss_intent.item())
            running_ret_loss += float(loss_ret.item())
            steps += 1

            if step_idx % 150 == 0 or step_idx == len(train_loader):
                print(
                    f"Epoch {epoch}/{epochs} step {step_idx}/{len(train_loader)} "
                    f"loss={running_loss/steps:.4f} "
                    f"(intent={running_intent_loss/steps:.4f}, ret={running_ret_loss/steps:.4f})"
                )

        val_intent_acc, val_recall5 = evaluate_validation(
            model, val_loader, kb_nodes, tokenizer, device
        )
        elapsed = time.time() - t0
        combined_score = 0.6 * val_intent_acc + 0.4 * val_recall5
        print(
            f"--> Epoch {epoch} done in {elapsed:.1f}s | "
            f"val_intent_acc={val_intent_acc:.4%} | val_vector_R@5={val_recall5:.4%} | "
            f"score={combined_score:.4f}"
        )

        if combined_score > best_score:
            best_score = combined_score
            # Save base HF encoder + intent head + base vocab
            model.encoder.save_pretrained(checkpoint_dir / "encoder")
            torch.save(
                model.intent_classifier.state_dict(),
                checkpoint_dir / "intent_classifier.pt",
            )
            # Save sorted vocab.txt matching base_vocab indices
            vocab_items = sorted(base_vocab.items(), key=lambda kv: kv[1])
            with open(checkpoint_dir / "vocab.txt", "w", encoding="utf-8") as vf:
                for tok, _ in vocab_items:
                    vf.write(tok + "\n")
            meta = {
                "base_model": base_model,
                "best_epoch": epoch,
                "val_intent_acc": val_intent_acc,
                "val_vector_recall_at_5": val_recall5,
                "vocab_size": len(vocab_items),
                "intent_labels": INTENT_LABELS,
            }
            (checkpoint_dir / "train_meta.json").write_text(
                json.dumps(meta, indent=2) + "\n", encoding="utf-8"
            )
            print(f"    Saved best checkpoint to {checkpoint_dir}")


def main() -> None:
    parser = argparse.ArgumentParser(description="Train dual-head Sara NLU model on MPS.")
    parser.add_argument("--base-model", type=str, default=DEFAULT_BASE_MODEL)
    parser.add_argument("--epochs", type=int, default=3)
    parser.add_argument("--batch-size", type=int, default=96)
    parser.add_argument("--lr-encoder", type=float, default=4e-5)
    parser.add_argument("--lr-head", type=float, default=3e-4)
    parser.add_argument("--retrieval-weight", type=float, default=0.75)
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--resume-checkpoint", type=Path, default=None)
    args = parser.parse_args()

    train(
        base_model=args.base_model,
        epochs=args.epochs,
        batch_size=args.batch_size,
        lr_encoder=args.lr_encoder,
        lr_head=args.lr_head,
        retrieval_weight=args.retrieval_weight,
        seed=args.seed,
        resume_checkpoint=args.resume_checkpoint,
    )


if __name__ == "__main__":
    main()
