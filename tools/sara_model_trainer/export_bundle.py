"""Encodes all KB nodes using the quantized INT8 ONNX model (`goalx-sara-nlu-v1`),
writes `kb_embeddings.json` (matching Dart `SaraInt8Quantizer` format),
writes `model_manifest.json`, and packages `goalx-sara-nlu-v1.zip`.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import zipfile
from pathlib import Path
from typing import Dict, List

import numpy as np
import onnxruntime as ort

from schema import (
    EMBEDDING_DIM,
    MAX_BUNDLE_BYTES,
    MAX_SEQ_LEN,
    MODEL_ID,
    MODEL_VERSION,
    SaraWordPieceTokenizer,
    format_kb_node_text,
    quantize_embedding_int8,
    save_intent_labels,
)

TRAINER_DIR = Path(__file__).resolve().parent
REPO_ROOT = Path(__file__).resolve().parents[2]
ARTIFACTS_DIR = TRAINER_DIR / "artifacts" / MODEL_ID
SEED_KB_PATH = REPO_ROOT / "tool" / "sara_kb" / "sources" / "seed_indian_finance.json"
EXTENDED_KB_PATH = (
    REPO_ROOT / "tool" / "sara_kb" / "sources" / "extended_indian_finance.json"
)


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


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest().lower()


def export_bundle(artifacts_dir: Path = ARTIFACTS_DIR) -> None:
    model_path = artifacts_dir / "model_int8.onnx"
    vocab_path = artifacts_dir / "vocab.txt"
    labels_path = artifacts_dir / "intent_labels.json"
    manifest_path = artifacts_dir / "model_manifest.json"
    kb_emb_path = artifacts_dir / "kb_embeddings.json"
    zip_path = artifacts_dir / f"{MODEL_ID}.zip"

    for req in (model_path, vocab_path):
        if not req.exists():
            raise FileNotFoundError(f"Missing required artifact: {req}")

    if not labels_path.exists():
        save_intent_labels(labels_path)

    tokenizer = SaraWordPieceTokenizer.from_vocab_file(vocab_path, max_seq_len=MAX_SEQ_LEN)
    sess = ort.InferenceSession(str(model_path), providers=["CPUExecutionProvider"])

    kb_nodes = _load_all_kb_nodes()
    kb_texts = [format_kb_node_text(n) for n in kb_nodes]

    # Compute INT8 embeddings via quantized ONNX model
    emb_records: List[dict] = []
    batch_size = 32
    for start in range(0, len(kb_nodes), batch_size):
        chunk_nodes = kb_nodes[start : start + batch_size]
        chunk_texts = kb_texts[start : start + batch_size]
        enc = tokenizer.encode_batch(chunk_texts, pad_to_max=False)
        ort_embs, _ = sess.run(
            ["embedding", "intent_logits"],
            {"input_ids": enc.input_ids, "attention_mask": enc.attention_mask},
        )
        for node, vec in zip(chunk_nodes, ort_embs):
            vec_np = np.asarray(vec, dtype=np.float32)
            q_vec, scale, zero = quantize_embedding_int8(vec_np)
            emb_records.append(
                {
                    "nodeId": node["nodeId"],
                    "dim": EMBEDDING_DIM,
                    "quantScale": scale,
                    "quantZero": zero,
                    "vecInt8Base64": base64.b64encode(q_vec.tobytes()).decode("ascii"),
                }
            )

    kb_emb_path.write_text(
        json.dumps(emb_records, indent=2) + "\n", encoding="utf-8"
    )
    print(f"Exported {len(emb_records)} INT8 KB embeddings to {kb_emb_path}")

    # Compute manifest covering core runtime files
    bundle_files = [model_path, vocab_path, labels_path]
    unzipped_core_bytes = sum(p.stat().st_size for p in bundle_files)
    file_hashes = {p.name: _sha256_file(p) for p in bundle_files}
    composite_sha = hashlib.sha256(
        json.dumps(file_hashes, sort_keys=True).encode("utf-8")
    ).hexdigest().lower()

    manifest = {
        "modelId": MODEL_ID,
        "version": MODEL_VERSION,
        "dim": EMBEDDING_DIM,
        "maxSeqLen": MAX_SEQ_LEN,
        "vocabSize": len(tokenizer.vocab),
        "bundleSha256": composite_sha,
        "modelSizeBytes": unzipped_core_bytes,
        "files": file_hashes,
    }
    manifest_path.write_text(
        json.dumps(manifest, indent=2) + "\n", encoding="utf-8"
    )

    total_unzipped = sum(
        p.stat().st_size for p in (model_path, vocab_path, labels_path, manifest_path)
    )
    manifest["modelSizeBytes"] = total_unzipped
    manifest_path.write_text(
        json.dumps(manifest, indent=2) + "\n", encoding="utf-8"
    )
    total_unzipped = sum(
        p.stat().st_size for p in (model_path, vocab_path, labels_path, manifest_path)
    )

    if total_unzipped > MAX_BUNDLE_BYTES:
        raise RuntimeError(
            f"Unzipped bundle size {total_unzipped} exceeds 60 MB limit ({MAX_BUNDLE_BYTES})."
        )

    with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for p in (model_path, vocab_path, labels_path, manifest_path):
            zf.write(p, arcname=p.name)

    zip_bytes = zip_path.stat().st_size
    print(
        f"Packaged {zip_path} (zipped={zip_bytes / (1024*1024):.2f} MB, "
        f"unzipped={total_unzipped / (1024*1024):.2f} MB)"
    )


def main() -> None:
    parser = argparse.ArgumentParser(description="Export KB embeddings and ONNX zip bundle.")
    parser.add_argument("--artifacts-dir", type=Path, default=ARTIFACTS_DIR)
    args = parser.parse_args()
    export_bundle(args.artifacts_dir)


if __name__ == "__main__":
    main()
