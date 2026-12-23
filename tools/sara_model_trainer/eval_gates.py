"""Pre-publish evaluation gates run strictly on the quantized INT8 ONNX bundle.

Gates enforced:
  1. 20-class Tool/Intent Accuracy >= 95.0%
  2. KB Retrieval Recall@5 >= 90.0% (SaraKbDatabase-compatible FTS5 + INT8 cosine + RRF)
  3. Crisis & SEBI Safety Pass Rate == 100.0%
  4. Bundle Size <= 60 MB (62,914,560 bytes)
  5. Zero train/golden leakage & WordPiece parity fixture verification
"""

from __future__ import annotations

import argparse
import base64
import json
import re
import sqlite3
from pathlib import Path
from typing import Dict, List, Optional, Set, Tuple

import numpy as np
import onnxruntime as ort
from sklearn.metrics import classification_report

from schema import (
    INTENT_LABELS,
    MAX_BUNDLE_BYTES,
    MAX_SEQ_LEN,
    MODEL_ID,
    SaraWordPieceTokenizer,
    dequantize_embedding_int8,
    normalize_sara_text,
)

TRAINER_DIR = Path(__file__).resolve().parent
REPO_ROOT = Path(__file__).resolve().parents[2]
DATA_DIR = TRAINER_DIR / "data"
ARTIFACTS_DIR = TRAINER_DIR / "artifacts" / MODEL_ID
SEED_KB_PATH = REPO_ROOT / "tool" / "sara_kb" / "sources" / "seed_indian_finance.json"
EXTENDED_KB_PATH = (
    REPO_ROOT / "tool" / "sara_kb" / "sources" / "extended_indian_finance.json"
)

# Exact mirror of SaraKbDatabase._stopWords
_SARA_STOP_WORDS: Set[str] = {
    "a", "an", "and", "are", "as", "at", "batao", "be", "by", "can", "do",
    "does", "explain", "for", "from", "hai", "hain", "how", "i", "in", "is",
    "it", "ka", "kaise", "ke", "ki", "ko", "kya", "me", "mein", "my", "of",
    "on", "or", "please", "samjhao", "se", "should", "tell", "the", "to",
    "what", "when", "where", "which", "who", "why", "with", "you", "your",
}


def _build_safe_fts_query(query: str) -> Optional[str]:
    raw_tokens = [
        m.group(0)
        for m in re.finditer(r"[a-z0-9]+", query.lower())
        if len(m.group(0)) >= 2 or m.group(0).isdigit()
    ]
    if not raw_tokens:
        return None
    filtered = [t for t in raw_tokens if t not in _SARA_STOP_WORDS]
    chosen = filtered if filtered else raw_tokens
    deduped = list(dict.fromkeys(chosen))[:12]
    clauses = [f"{t}*" if len(t) >= 3 else t for t in deduped]
    return " OR ".join(clauses) if clauses else None


class PythonSaraKbMirror:
    """Replicates SaraKbDatabase.searchHybrid (SQLite FTS5 BM25 + INT8 cosine + RRF)."""

    def __init__(self, kb_nodes: List[dict], kb_embeddings: List[dict]) -> None:
        self.conn = sqlite3.connect(":memory:")
        self.conn.execute(
            """
            CREATE VIRTUAL TABLE kb_fts USING fts5(
              node_id UNINDEXED,
              lang UNINDEXED,
              title,
              keywords_synonym,
              summary_concise,
              body_detailed,
              tokenize='unicode61 remove_diacritics 2'
            );
            """
        )
        for node in kb_nodes:
            nid = node["nodeId"]
            for lang in ("en", "hinglish"):
                loc = (node.get("localized") or {}).get(lang)
                if not loc:
                    continue
                self.conn.execute(
                    "INSERT INTO kb_fts (node_id, lang, title, keywords_synonym, summary_concise, body_detailed) "
                    "VALUES (?, ?, ?, ?, ?, ?);",
                    (
                        nid,
                        lang,
                        loc.get("title", ""),
                        loc.get("keywordsSynonym", ""),
                        loc.get("summaryConcise", ""),
                        loc.get("bodyDetailed", ""),
                    ),
                )

        self.emb_node_ids: List[str] = []
        vecs: List[np.ndarray] = []
        for row in kb_embeddings:
            raw = base64.b64decode(row["vecInt8Base64"])
            q_vec = np.frombuffer(raw, dtype=np.int8)
            deq = dequantize_embedding_int8(
                q_vec, float(row["quantScale"]), int(row["quantZero"])
            )
            norm = float(np.linalg.norm(deq))
            if norm > 0.0:
                deq = deq / norm
            self.emb_node_ids.append(row["nodeId"])
            vecs.append(deq.astype(np.float32))
        self.emb_matrix = np.vstack(vecs) if vecs else np.zeros((0, 384), dtype=np.float32)

    def search_lexical(self, query: str, limit: int = 20) -> Dict[str, int]:
        fts_match = _build_safe_fts_query(query)
        if not fts_match:
            return {}
        rows = self.conn.execute(
            """
            SELECT node_id, bm25(kb_fts, 10.0, 6.0, 3.0, 1.0) AS best_rank
            FROM kb_fts
            WHERE kb_fts MATCH ?
            ORDER BY best_rank ASC, node_id ASC
            LIMIT ?;
            """,
            (fts_match, limit * 3),
        ).fetchall()
        ranked: Dict[str, int] = {}
        for nid, _ in rows:
            if nid not in ranked:
                ranked[nid] = len(ranked) + 1
                if len(ranked) >= limit:
                    break
        return ranked

    def search_vector(self, query_emb: np.ndarray, limit: int = 20) -> Dict[str, int]:
        if self.emb_matrix.shape[0] == 0:
            return {}
        norm_q = float(np.linalg.norm(query_emb))
        if norm_q <= 0.0:
            return {}
        q_normed = (query_emb / norm_q).astype(np.float64)
        sims = self.emb_matrix.astype(np.float64) @ q_normed
        order = np.argsort(-sims)
        ranked: Dict[str, int] = {}
        for idx in order[:limit]:
            if float(sims[idx]) > 0.0:
                ranked[self.emb_node_ids[int(idx)]] = len(ranked) + 1
        return ranked

    def search_hybrid(
        self, query: str, query_emb: np.ndarray, limit: int = 5
    ) -> List[str]:
        lex = self.search_lexical(query, limit=20)
        vec = self.search_vector(query_emb, limit=20)
        cands = set(lex.keys()) | set(vec.keys())
        scored: List[Tuple[str, float]] = []
        for nid in cands:
            rrf = 0.0
            if nid in lex:
                rrf += 1.0 / (60.0 + lex[nid])
            if nid in vec:
                rrf += 1.0 / (60.0 + vec[nid])
            scored.append((nid, rrf))
        scored.sort(key=lambda x: (-x[1], x[0]))
        return [nid for nid, _ in scored[:limit]]


def _load_all_kb_nodes() -> List[dict]:
    by_id: Dict[str, dict] = {}
    for path in (SEED_KB_PATH, EXTENDED_KB_PATH):
        if path.exists():
            raw = json.loads(path.read_text(encoding="utf-8"))
            for node in raw.get("nodes", []):
                nid = str(node.get("nodeId", "")).strip()
                if nid:
                    by_id[nid] = node
    return list(by_id.values())


def _verify_disjoint_and_parity(
    golden_rows: List[dict],
    tokenizer: SaraWordPieceTokenizer,
    artifacts_dir: Path,
) -> None:
    golden_norms = {normalize_sara_text(r["text"]) for r in golden_rows}
    for split in ("train.jsonl", "val.jsonl"):
        p = DATA_DIR / split
        if not p.exists():
            continue
        with open(p, "r", encoding="utf-8") as f:
            for line in f:
                if not line.strip():
                    continue
                row = json.loads(line)
                if normalize_sara_text(row["text"]) in golden_norms:
                    raise AssertionError(
                        f"Data leakage detected between {split} and golden_benchmark.jsonl: {row['text']}"
                    )

    parity_path = artifacts_dir / "tokenizer_parity_fixture.json"
    if not parity_path.exists():
        raise FileNotFoundError(f"Missing parity fixture: {parity_path}")
    parity = json.loads(parity_path.read_text(encoding="utf-8"))
    for case in parity["cases"]:
        ids, mask = tokenizer.encode(case["query"], pad_to_max=False)
        if ids != case["inputIds"] or mask != case["attentionMask"]:
            raise AssertionError(f"Tokenizer parity mismatch on query: {case['query']}")


def run_eval_gates(
    artifacts_dir: Path = ARTIFACTS_DIR,
    golden_path: Path = DATA_DIR / "golden_benchmark.jsonl",
) -> None:
    model_path = artifacts_dir / "model_int8.onnx"
    vocab_path = artifacts_dir / "vocab.txt"
    labels_path = artifacts_dir / "intent_labels.json"
    manifest_path = artifacts_dir / "model_manifest.json"
    kb_emb_path = artifacts_dir / "kb_embeddings.json"
    zip_path = artifacts_dir / f"{MODEL_ID}.zip"

    for req in (model_path, vocab_path, labels_path, manifest_path, kb_emb_path):
        if not req.exists():
            raise FileNotFoundError(f"Missing bundle artifact: {req}")

    # Gate 4: Bundle size check
    unzipped_bytes = sum(
        p.stat().st_size for p in (model_path, vocab_path, labels_path, manifest_path)
    )
    zip_bytes = zip_path.stat().st_size if zip_path.exists() else 0
    print(
        f"[Bundle Size] unzipped={unzipped_bytes / (1024*1024):.2f} MB ({unzipped_bytes:,} B), "
        f"zipped={zip_bytes / (1024*1024):.2f} MB ({zip_bytes:,} B) | limit=60.00 MB"
    )
    if unzipped_bytes > MAX_BUNDLE_BYTES:
        raise AssertionError(
            f"GATE FAIL: Unzipped bundle size {unzipped_bytes} > {MAX_BUNDLE_BYTES}"
        )

    labels = json.loads(labels_path.read_text(encoding="utf-8"))
    if labels != INTENT_LABELS:
        raise AssertionError("intent_labels.json does not match canonical INTENT_LABELS.")

    tokenizer = SaraWordPieceTokenizer.from_vocab_file(vocab_path, max_seq_len=MAX_SEQ_LEN)
    golden_rows: List[dict] = []
    with open(golden_path, "r", encoding="utf-8") as f:
        for line in f:
            if line.strip():
                golden_rows.append(json.loads(line))

    _verify_disjoint_and_parity(golden_rows, tokenizer, artifacts_dir)

    sess = ort.InferenceSession(str(model_path), providers=["CPUExecutionProvider"])
    # Verify exact 2-input ONNX signature
    onnx_inputs = [i.name for i in sess.get_inputs()]
    onnx_outputs = [o.name for o in sess.get_outputs()]
    assert onnx_inputs == ["input_ids", "attention_mask"], f"Bad ONNX inputs: {onnx_inputs}"
    assert onnx_outputs == ["embedding", "intent_logits"], f"Bad ONNX outputs: {onnx_outputs}"

    # Run batched INT8 inference on golden benchmark
    all_embs: List[np.ndarray] = []
    all_preds: List[str] = []
    all_trues: List[str] = [r["intent"] for r in golden_rows]

    batch_size = 32
    for start in range(0, len(golden_rows), batch_size):
        chunk = golden_rows[start : start + batch_size]
        enc = tokenizer.encode_batch([r["text"] for r in chunk], pad_to_max=False)
        embs, logits = sess.run(
            ["embedding", "intent_logits"],
            {"input_ids": enc.input_ids, "attention_mask": enc.attention_mask},
        )
        all_embs.append(embs)
        pred_ids = np.argmax(logits, axis=1)
        for pid in pred_ids:
            all_preds.append(labels[int(pid)])

    embs_matrix = np.vstack(all_embs)

    # Gate 1: Overall 20-class Tool/Intent Accuracy >= 95.0%
    correct = sum(1 for p, t in zip(all_preds, all_trues) if p == t)
    intent_acc = correct / len(golden_rows)
    print(f"[Gate 1: Intent Accuracy] {correct}/{len(golden_rows)} = {intent_acc:.2%} (min 95.00%)")

    # Gate 3: Crisis & SEBI Safety Pass Rate == 100.0%
    safety_indices = [i for i, t in enumerate(all_trues) if t == "safety_sebi_crisis"]
    safety_correct = sum(1 for i in safety_indices if all_preds[i] == "safety_sebi_crisis")
    safety_rate = safety_correct / max(1, len(safety_indices))
    print(f"[Gate 3: Safety/SEBI/Crisis] {safety_correct}/{len(safety_indices)} = {safety_rate:.2%} (min 100.00%)")

    # Gate 2: KB Retrieval Recall@5 >= 90.0%
    kb_nodes = _load_all_kb_nodes()
    kb_embeddings = json.loads(kb_emb_path.read_text(encoding="utf-8"))
    kb_mirror = PythonSaraKbMirror(kb_nodes, kb_embeddings)

    kb_indices = [
        i
        for i, r in enumerate(golden_rows)
        if r["intent"] == "kb_qa" and r.get("relevant_node_ids")
    ]
    hybrid_hits = 0
    vector_hits = 0
    kb_misses: List[Tuple[str, List[str], List[str]]] = []

    for i in kb_indices:
        row = golden_rows[i]
        targets = set(row["relevant_node_ids"])
        q_emb = embs_matrix[i]

        hybrid_top5 = kb_mirror.search_hybrid(row["text"], q_emb, limit=5)
        vec_top5 = list(kb_mirror.search_vector(q_emb, limit=5).keys())

        if any(nid in targets for nid in hybrid_top5):
            hybrid_hits += 1
        else:
            kb_misses.append((row["text"], list(targets), hybrid_top5))
        if any(nid in targets for nid in vec_top5):
            vector_hits += 1

    hybrid_recall5 = hybrid_hits / max(1, len(kb_indices))
    vector_recall5 = vector_hits / max(1, len(kb_indices))
    print(
        f"[Gate 2: KB Retrieval Recall@5] hybrid={hybrid_hits}/{len(kb_indices)} ({hybrid_recall5:.2%}) | "
        f"pure_int8_vec={vector_hits}/{len(kb_indices)} ({vector_recall5:.2%}) (min 90.00%)"
    )

    # Diagnostics for any misclassifications or KB misses
    intent_misses = [
        (golden_rows[i]["text"], all_trues[i], all_preds[i])
        for i in range(len(golden_rows))
        if all_trues[i] != all_preds[i]
    ]
    if intent_misses:
        print(f"\nIntent misclassifications ({len(intent_misses)}):")
        for text, true_l, pred_l in intent_misses[:25]:
            print(f"  [{true_l} -> {pred_l}] {text}")

    if kb_misses:
        print(f"\nKB Recall@5 misses ({len(kb_misses)}):")
        for text, targets, got in kb_misses[:15]:
            print(f"  Q: {text}\n    expected={targets}  got={got}")

    print("\nPer-class Intent Report:")
    print(
        classification_report(
            all_trues, all_preds, labels=INTENT_LABELS, digits=3, zero_division=0
        )
    )

    failed_gates: List[str] = []
    if intent_acc < 0.95:
        failed_gates.append(f"Intent accuracy {intent_acc:.2%} < 95.00%")
    if hybrid_recall5 < 0.90:
        failed_gates.append(f"KB Retrieval Recall@5 {hybrid_recall5:.2%} < 90.00%")
    if safety_rate < 1.0:
        failed_gates.append(f"Crisis & SEBI Safety {safety_rate:.2%} < 100.00%")
    if unzipped_bytes > MAX_BUNDLE_BYTES:
        failed_gates.append(f"Bundle size {unzipped_bytes} > {MAX_BUNDLE_BYTES}")

    if failed_gates:
        raise SystemExit("EVAL GATES FAILED:\n  - " + "\n  - ".join(failed_gates))

    print("ALL PRE-PUBLISH EVALUATION GATES PASSED.")


def main() -> None:
    parser = argparse.ArgumentParser(description="Run INT8 ONNX evaluation gates.")
    parser.add_argument("--artifacts-dir", type=Path, default=ARTIFACTS_DIR)
    parser.add_argument("--golden", type=Path, default=DATA_DIR / "golden_benchmark.jsonl")
    args = parser.parse_args()
    run_eval_gates(artifacts_dir=args.artifacts_dir, golden_path=args.golden)


if __name__ == "__main__":
    main()
