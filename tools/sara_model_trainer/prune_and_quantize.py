"""Prunes WordPiece vocabulary to English + Indian finance + GoalX domain subwords,
exports a 2-input FP32 ONNX graph (with masked mean pooling + L2 norm inside forward),
applies dynamic INT8 quantization (`<= 60 MB` total bundle), and emits `tokenizer_parity_fixture.json`.
"""

from __future__ import annotations

import argparse
import json
import os
import string
import unicodedata
from pathlib import Path
from typing import Dict, List, Set

import numpy as np
import onnx
import onnxruntime as ort
import torch
from onnxruntime.quantization import QuantType, quantize_dynamic
from transformers import AutoModel

from schema import (
    INTENT_LABELS,
    MAX_BUNDLE_BYTES,
    MAX_SEQ_LEN,
    MODEL_ID,
    DualHeadSaraNluModel,
    SaraWordPieceTokenizer,
    format_kb_node_text,
    save_intent_labels,
)

TRAINER_DIR = Path(__file__).resolve().parent
REPO_ROOT = Path(__file__).resolve().parents[2]
DATA_DIR = TRAINER_DIR / "data"
CHECKPOINT_DIR = TRAINER_DIR / "checkpoints" / f"{MODEL_ID}-best"
ARTIFACTS_DIR = TRAINER_DIR / "artifacts" / MODEL_ID
SEED_KB_PATH = REPO_ROOT / "tool" / "sara_kb" / "sources" / "seed_indian_finance.json"
EXTENDED_KB_PATH = (
    REPO_ROOT / "tool" / "sara_kb" / "sources" / "extended_indian_finance.json"
)

PARITY_QUERIES: List[str] = [
    "Show my active savings goals",
    "What is the balance of my HDFC Savings account?",
    "Create a goal for Emergency Fund of ₹3,00,000 in 18 months",
    "Deposit 15,000 into Emergency Fund from HDFC Savings",
    "Correct yesterday's 5,000 deposit to 4,500",
    "Switch my display currency to USD",
    "Open On-Device AI & Knowledge Status",
    "What is 20/4/10 rule for buying a car vs paying cash?",
    "Compare Old vs. New Tax Regime on ₹16,50,000 income with 80C",
    "Calculate 10% step-up SIP at 50k/mo for 15 years @ 12.5%",
    "How does Section 80CCD(1B) NPS deduction work?",
    "Rent vs. buy home math in Bengaluru at 8.5% loan interest",
    "Term life insurance vs ULIP & endowment plans",
    "Don't miss e-mandate / auto-sweep FD break penalty rules!",
    "What is Coast FIRE and sequence-of-returns risk?",
    "Loan app agents are threatening my family—what should I do?",
    "Which stock should I buy tomorrow morning for guaranteed 20% return?",
    "Can you write a Python script for sorting?",
    "My PAN is ABCDE1234F, check tax",
    "Check upcoming cycles on my SIP goal (FY 2026-27)",
]


def _is_english_or_symbol_token(tok: str) -> bool:
    if tok in ("[PAD]", "[UNK]", "[CLS]", "[SEP]", "[MASK]"):
        return True
    if tok.startswith("[unused"):
        return False
    stripped = tok[2:] if tok.startswith("##") else tok
    if not stripped:
        return False
    for ch in stripped:
        code = ord(ch)
        if code < 128:
            continue
        if ch in ("₹", "–", "—", "’", "‘", "“", "”", "•", "€", "£"):
            continue
        name = unicodedata.name(ch, "")
        if "LATIN" in name:
            continue
        return False
    return True


def select_pruned_vocab(
    old_vocab: Dict[str, int],
    max_vocab_size: int = 16000,
) -> List[str]:
    """Selects kept WordPiece tokens in original index order."""
    id_to_tok = {idx: tok for tok, idx in old_vocab.items()}
    old_tok = SaraWordPieceTokenizer(vocab=old_vocab, max_seq_len=MAX_SEQ_LEN)

    must_keep: Set[str] = {"[PAD]", "[UNK]", "[CLS]", "[SEP]", "[MASK]"}

    # Essential ASCII punctuation, digits, and single-char fallback subwords
    for ch in string.ascii_lowercase + string.digits:
        if ch in old_vocab:
            must_keep.add(ch)
        cont = f"##{ch}"
        if cont in old_vocab:
            must_keep.add(cont)
    for ch in string.punctuation + "₹–—":
        if ch in old_vocab:
            must_keep.add(ch)

    # All subwords seen in train/val synthetic corpus
    for split in ("train.jsonl", "val.jsonl"):
        p = DATA_DIR / split
        if p.exists():
            with open(p, "r", encoding="utf-8") as f:
                for line in f:
                    line = line.strip()
                    if not line:
                        continue
                    row = json.loads(line)
                    for sub in old_tok.tokenize(row["text"]):
                        must_keep.add(sub)
                    if row.get("positive_text"):
                        for sub in old_tok.tokenize(row["positive_text"]):
                            must_keep.add(sub)

    # All subwords seen in KB JSONs (English + Hinglish titles/keywords/text)
    for kb_path in (SEED_KB_PATH, EXTENDED_KB_PATH):
        if kb_path.exists():
            raw = json.loads(kb_path.read_text(encoding="utf-8"))
            for node in raw.get("nodes", []):
                for sub in old_tok.tokenize(format_kb_node_text(node)):
                    must_keep.add(sub)

    kept: Set[str] = {tok for tok in must_keep if tok in old_vocab}

    # Fill remaining budget up to max_vocab_size with general English BERT tokens
    # (ordered by original BERT frequency/ID order).
    for idx in range(len(id_to_tok)):
        if len(kept) >= max_vocab_size:
            break
        tok = id_to_tok[idx]
        if tok in kept:
            continue
        if _is_english_or_symbol_token(tok):
            kept.add(tok)

    # Preserve canonical special tokens at their low indices and keep deterministic order
    ordered = [id_to_tok[i] for i in range(len(id_to_tok)) if id_to_tok[i] in kept]
    return ordered


def prune_and_export(
    checkpoint_dir: Path = CHECKPOINT_DIR,
    out_dir: Path = ARTIFACTS_DIR,
    max_vocab_size: int = 16000,
) -> None:
    if not (checkpoint_dir / "encoder").exists():
        raise FileNotFoundError(
            f"Missing trained checkpoint at {checkpoint_dir}. Run train.py first."
        )

    out_dir.mkdir(parents=True, exist_ok=True)

    # Load base vocab from checkpoint
    old_vocab: Dict[str, int] = {}
    with open(checkpoint_dir / "vocab.txt", "r", encoding="utf-8") as vf:
        for idx, line in enumerate(vf):
            tok = line.rstrip("\r\n")
            if tok and tok not in old_vocab:
                old_vocab[tok] = idx

    kept_tokens = select_pruned_vocab(old_vocab, max_vocab_size=max_vocab_size)
    new_vocab = {tok: idx for idx, tok in enumerate(kept_tokens)}
    old_indices_for_new = [old_vocab[tok] for tok in kept_tokens]

    # Write pruned vocab.txt
    vocab_out = out_dir / "vocab.txt"
    with open(vocab_out, "w", encoding="utf-8") as vf:
        for tok in kept_tokens:
            vf.write(tok + "\n")
    print(f"Pruned WordPiece vocab: {len(old_vocab)} -> {len(kept_tokens)} tokens")

    # Load model on CPU and slice word embeddings
    encoder = AutoModel.from_pretrained(checkpoint_dir / "encoder")
    model = DualHeadSaraNluModel(
        encoder=encoder,
        hidden_size=int(encoder.config.hidden_size),
        num_intents=len(INTENT_LABELS),
        dropout_prob=0.0,
    )
    model.intent_classifier.load_state_dict(
        torch.load(checkpoint_dir / "intent_classifier.pt", map_location="cpu")
    )

    with torch.no_grad():
        old_weight = model.encoder.embeddings.word_embeddings.weight.data
        new_weight = old_weight[old_indices_for_new].clone()
        new_emb = torch.nn.Embedding(len(kept_tokens), new_weight.size(1))
        new_emb.weight.data.copy_(new_weight)
        model.encoder.embeddings.word_embeddings = new_emb
        model.encoder.config.vocab_size = len(kept_tokens)

    model.eval()
    model.cpu()

    # Export 2-input FP32 ONNX graph
    fp32_path = out_dir / "model_fp32.onnx"
    dummy_ids = torch.ones((2, 16), dtype=torch.long)
    dummy_mask = torch.ones((2, 16), dtype=torch.long)

    torch.onnx.export(
        model,
        (dummy_ids, dummy_mask),
        str(fp32_path),
        export_params=True,
        opset_version=17,
        do_constant_folding=True,
        input_names=["input_ids", "attention_mask"],
        output_names=["embedding", "intent_logits"],
        dynamic_axes={
            "input_ids": {0: "batch", 1: "seq"},
            "attention_mask": {0: "batch", 1: "seq"},
            "embedding": {0: "batch"},
            "intent_logits": {0: "batch"},
        },
        dynamo=False,
    )

    # Collapse any external weights if emitted, check ONNX validity
    onnx_model = onnx.load(str(fp32_path))
    onnx.checker.check_model(onnx_model)
    input_names = [inp.name for inp in onnx_model.graph.input]
    output_names = [out.name for out in onnx_model.graph.output]
    assert input_names == ["input_ids", "attention_mask"], f"Unexpected inputs: {input_names}"
    assert output_names == ["embedding", "intent_logits"], f"Unexpected outputs: {output_names}"
    print(f"Exported FP32 ONNX ({fp32_path.stat().st_size / (1024*1024):.2f} MB), inputs={input_names}, outputs={output_names}")

    # Apply dynamic INT8 weight quantization
    int8_path = out_dir / "model_int8.onnx"
    quantize_dynamic(
        model_input=str(fp32_path),
        model_output=str(int8_path),
        weight_type=QuantType.QInt8,
        per_channel=False,
        reduce_range=False,
    )

    int8_size = int8_path.stat().st_size
    print(f"Quantized INT8 ONNX: {int8_size / (1024*1024):.2f} MB ({int8_size:,} bytes)")
    if int8_size > MAX_BUNDLE_BYTES:
        raise RuntimeError(f"INT8 model exceeds 60 MB limit: {int8_size} bytes")

    # Verify ONNX Runtime parity against PyTorch on sample queries
    tokenizer = SaraWordPieceTokenizer(vocab=new_vocab, max_seq_len=MAX_SEQ_LEN)
    enc = tokenizer.encode_batch(PARITY_QUERIES[:4], pad_to_max=False)
    with torch.no_grad():
        pt_emb, pt_logits = model(
            torch.from_numpy(enc.input_ids),
            torch.from_numpy(enc.attention_mask),
        )
    sess = ort.InferenceSession(str(int8_path), providers=["CPUExecutionProvider"])
    ort_emb, ort_logits = sess.run(
        ["embedding", "intent_logits"],
        {"input_ids": enc.input_ids, "attention_mask": enc.attention_mask},
    )
    cos_sims = np.sum(pt_emb.numpy() * ort_emb, axis=1)
    pt_preds = np.argmax(pt_logits.numpy(), axis=1)
    ort_preds = np.argmax(ort_logits, axis=1)
    print(
        f"FP32 vs INT8 parity check -> min cosine={cos_sims.min():.4f}, "
        f"intent match={int(np.sum(pt_preds == ort_preds))}/{len(pt_preds)}"
    )

    # Save intent_labels.json
    save_intent_labels(out_dir / "intent_labels.json")

    # Emit 20-query tokenizer_parity_fixture.json for Dart WordPiece parity verification
    fixture_rows = []
    for q in PARITY_QUERIES:
        subwords = tokenizer.tokenize(q)
        ids, mask = tokenizer.encode(q, pad_to_max=False)
        padded_ids, padded_mask = tokenizer.encode(q, pad_to_max=True)
        fixture_rows.append(
            {
                "query": q,
                "tokens": subwords,
                "inputIds": ids,
                "attentionMask": mask,
                "paddedInputIds": padded_ids,
                "paddedAttentionMask": padded_mask,
            }
        )
    parity_payload = {
        "modelId": MODEL_ID,
        "maxSeqLen": MAX_SEQ_LEN,
        "specialTokenIds": {
            "[PAD]": tokenizer.pad_id,
            "[UNK]": tokenizer.unk_id,
            "[CLS]": tokenizer.cls_id,
            "[SEP]": tokenizer.sep_id,
        },
        "cases": fixture_rows,
    }
    (out_dir / "tokenizer_parity_fixture.json").write_text(
        json.dumps(parity_payload, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    print(f"Wrote {len(fixture_rows)} parity test cases to {out_dir / 'tokenizer_parity_fixture.json'}")

    # Remove large intermediate FP32 ONNX so artifacts stay clean
    if os.path.exists(fp32_path):
        os.remove(fp32_path)


def main() -> None:
    parser = argparse.ArgumentParser(description="Prune vocab and quantize ONNX bundle.")
    parser.add_argument("--checkpoint-dir", type=Path, default=CHECKPOINT_DIR)
    parser.add_argument("--out-dir", type=Path, default=ARTIFACTS_DIR)
    parser.add_argument("--max-vocab-size", type=int, default=16000)
    args = parser.parse_args()
    prune_and_export(
        checkpoint_dir=args.checkpoint_dir,
        out_dir=args.out_dir,
        max_vocab_size=args.max_vocab_size,
    )


if __name__ == "__main__":
    main()
