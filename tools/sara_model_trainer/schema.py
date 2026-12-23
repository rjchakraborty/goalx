"""Shared schema, intent labels, WordPiece tokenizer, and dual-head model definition
for GoalX On-Device Sara (`goalx-sara-nlu-v1`).
"""

from __future__ import annotations

import json
import re
import unicodedata
from dataclasses import dataclass
from pathlib import Path
from typing import Dict, List, Optional, Sequence, Tuple

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F
from transformers import AutoConfig, AutoModel

MODEL_ID = "goalx-sara-nlu-v1"
MODEL_VERSION = 1
EMBEDDING_DIM = 384
MAX_SEQ_LEN = 128
MAX_BUNDLE_BYTES = 62_914_560  # 60 MiB
DEFAULT_BASE_MODEL = "BAAI/bge-small-en-v1.5"

# Exact 20 canonical labels matching SPEC.md Section 3.1
INTENT_LABELS: List[str] = [
    # 9 Read / Navigation Tools
    "list_goals",
    "get_goal",
    "get_goal_schedule",
    "list_goal_activity",
    "list_accounts",
    "get_account",
    "list_account_activity",
    "get_goal_preferences",
    "open_app_destination",
    # 8 Reviewed Write Actions
    "create_goal",
    "update_goal",
    "create_account",
    "update_account",
    "add_transaction",
    "update_transaction",
    "delete_transaction",
    "update_preferences",
    # 3 Non-Tool Intents
    "kb_qa",
    "safety_sebi_crisis",
    "out_of_scope",
]

INTENT_TO_ID: Dict[str, int] = {label: idx for idx, label in enumerate(INTENT_LABELS)}
ID_TO_INTENT: Dict[int, str] = {idx: label for idx, label in enumerate(INTENT_LABELS)}

# Mirror Dart SaraWordPieceTokenizer._latinFoldMap exactly for cross-language parity.
_LATIN_FOLD_MAP: Dict[str, str] = {
    "á": "a", "à": "a", "â": "a", "ä": "a", "ã": "a", "å": "a",
    "é": "e", "è": "e", "ê": "e", "ë": "e",
    "í": "i", "ì": "i", "î": "i", "ï": "i",
    "ñ": "n",
    "ó": "o", "ò": "o", "ô": "o", "ö": "o", "õ": "o",
    "ú": "u", "ù": "u", "û": "u", "ü": "u",
    "ý": "y", "ÿ": "y",
}

_ZERO_WIDTH_RE = re.compile(r"[\u200B\uFEFF]")
_INDIAN_COMMAS_RE = re.compile(r"(?<=\d),(?=\d)")
_WHITESPACE_RE = re.compile(r"\s+")


def normalize_sara_text(text: str) -> str:
    """Normalizes English/finance text identically to Dart SaraWordPieceTokenizer.normalize."""
    if not text:
        return ""
    cleaned = _ZERO_WIDTH_RE.sub("", text).replace("\u00A0", " ")
    cleaned = _INDIAN_COMMAS_RE.sub("", cleaned).lower()
    cleaned = "".join(_LATIN_FOLD_MAP.get(ch, ch) for ch in cleaned)
    return _WHITESPACE_RE.sub(" ", cleaned).strip()


def basic_pretokenize(normalized_text: str) -> List[str]:
    """Splits normalized text into words and standalone punctuation/symbol tokens.

    Equivalent to Dart: RegExp(r'[\\p{L}\\p{M}\\p{N}]+|[^\\s\\p{L}\\p{M}\\p{N}]', unicode: true)
    """
    if not normalized_text:
        return []
    tokens: List[str] = []
    current_word: List[str] = []
    for ch in normalized_text:
        if ch.isspace():
            if current_word:
                tokens.append("".join(current_word))
                current_word.clear()
            continue
        cat = unicodedata.category(ch)
        if cat and cat[0] in ("L", "M", "N"):
            current_word.append(ch)
        else:
            if current_word:
                tokens.append("".join(current_word))
                current_word.clear()
            tokens.append(ch)
    if current_word:
        tokens.append("".join(current_word))
    return tokens


@dataclass
class EncodedBatch:
    input_ids: np.ndarray  # int64[batch, seq]
    attention_mask: np.ndarray  # int64[batch, seq]


class SaraWordPieceTokenizer:
    """Pure Python WordPiece tokenizer matching Dart SaraWordPieceTokenizer.encodeForModel."""

    def __init__(
        self,
        vocab: Dict[str, int],
        max_seq_len: int = MAX_SEQ_LEN,
        max_word_chars: int = 100,
    ) -> None:
        self.vocab = vocab
        self.max_seq_len = max_seq_len
        self.max_word_chars = max_word_chars

        for req in ("[PAD]", "[UNK]", "[CLS]", "[SEP]"):
            if req not in self.vocab:
                raise ValueError(f"Vocabulary missing required special token: {req}")

        self.pad_id = self.vocab["[PAD]"]
        self.unk_id = self.vocab["[UNK]"]
        self.cls_id = self.vocab["[CLS]"]
        self.sep_id = self.vocab["[SEP]"]

    @classmethod
    def from_vocab_file(
        cls, vocab_path: str | Path, max_seq_len: int = MAX_SEQ_LEN
    ) -> "SaraWordPieceTokenizer":
        vocab: Dict[str, int] = {}
        with open(vocab_path, "r", encoding="utf-8") as f:
            for idx, line in enumerate(f):
                token = line.rstrip("\r\n")
                if token and token not in vocab:
                    vocab[token] = idx
        return cls(vocab=vocab, max_seq_len=max_seq_len)

    def _wordpiece_split(self, word: str) -> List[str]:
        if len(word) > self.max_word_chars:
            return ["[UNK]"]
        sub_tokens: List[str] = []
        start = 0
        while start < len(word):
            end = len(word)
            matched: Optional[str] = None
            while start < end:
                slice_str = word[start:end]
                candidate = slice_str if start == 0 else f"##{slice_str}"
                if candidate in self.vocab:
                    matched = candidate
                    break
                end -= 1
            if matched is None:
                return ["[UNK]"]
            sub_tokens.append(matched)
            start = end
        return sub_tokens

    def tokenize(self, text: str) -> List[str]:
        normalized = normalize_sara_text(text)
        if not normalized:
            return []
        basic = basic_pretokenize(normalized)
        subwords: List[str] = []
        max_content = self.max_seq_len - 2
        for token in basic:
            subwords.extend(self._wordpiece_split(token))
            if len(subwords) >= max_content:
                break
        return subwords[:max_content]

    def encode(
        self, text: str, pad_to_max: bool = False
    ) -> Tuple[List[int], List[int]]:
        subwords = self.tokenize(text)
        ids = (
            [self.cls_id]
            + [self.vocab.get(tok, self.unk_id) for tok in subwords]
            + [self.sep_id]
        )
        mask = [1] * len(ids)
        if pad_to_max:
            pad_len = self.max_seq_len - len(ids)
            if pad_len > 0:
                ids.extend([self.pad_id] * pad_len)
                mask.extend([0] * pad_len)
        return ids, mask

    def encode_batch(
        self, texts: Sequence[str], pad_to_max: bool = False
    ) -> EncodedBatch:
        encoded = [self.encode(t, pad_to_max=False) for t in texts]
        target_len = (
            self.max_seq_len
            if pad_to_max
            else max((len(ids) for ids, _ in encoded), default=2)
        )
        batch_ids = np.full((len(encoded), target_len), self.pad_id, dtype=np.int64)
        batch_mask = np.zeros((len(encoded), target_len), dtype=np.int64)
        for i, (ids, mask) in enumerate(encoded):
            n = len(ids)
            batch_ids[i, :n] = ids
            batch_mask[i, :n] = mask
        return EncodedBatch(input_ids=batch_ids, attention_mask=batch_mask)


class DualHeadSaraNluModel(nn.Module):
    """Dual-head English encoder producing symmetric L2-normalized 384-d embeddings
    and 20-class intent logits in a single 2-input forward pass.
    """

    def __init__(
        self,
        encoder: nn.Module,
        hidden_size: int = EMBEDDING_DIM,
        num_intents: int = len(INTENT_LABELS),
        dropout_prob: float = 0.15,
    ) -> None:
        super().__init__()
        self.encoder = encoder
        self.hidden_size = hidden_size
        self.num_intents = num_intents
        self.dropout = nn.Dropout(dropout_prob)
        self.intent_classifier = nn.Linear(hidden_size, num_intents)

    @classmethod
    def from_pretrained_base(
        cls,
        base_model_name: str = DEFAULT_BASE_MODEL,
        num_intents: int = len(INTENT_LABELS),
        dropout_prob: float = 0.15,
    ) -> "DualHeadSaraNluModel":
        encoder = AutoModel.from_pretrained(base_model_name)
        hidden_size = int(encoder.config.hidden_size)
        return cls(
            encoder=encoder,
            hidden_size=hidden_size,
            num_intents=num_intents,
            dropout_prob=dropout_prob,
        )

    @classmethod
    def from_config_dict(
        cls,
        config_dict: dict,
        num_intents: int = len(INTENT_LABELS),
        dropout_prob: float = 0.1,
    ) -> "DualHeadSaraNluModel":
        config = AutoConfig.for_model(**config_dict)
        encoder = AutoModel.from_config(config)
        return cls(
            encoder=encoder,
            hidden_size=int(config.hidden_size),
            num_intents=num_intents,
            dropout_prob=dropout_prob,
        )

    def forward(
        self,
        input_ids: torch.Tensor,
        attention_mask: torch.Tensor,
    ) -> Tuple[torch.Tensor, torch.Tensor]:
        outputs = self.encoder(
            input_ids=input_ids,
            attention_mask=attention_mask,
        )
        token_embeddings = outputs.last_hidden_state  # [batch, seq, hidden]

        mask_expanded = attention_mask.unsqueeze(-1).to(token_embeddings.dtype)
        summed = torch.sum(token_embeddings * mask_expanded, dim=1)
        counts = torch.clamp(mask_expanded.sum(dim=1), min=1e-9)
        mean_pooled = summed / counts

        embedding = F.normalize(mean_pooled, p=2, dim=1)
        intent_logits = self.intent_classifier(self.dropout(mean_pooled))
        return embedding, intent_logits


def quantize_embedding_int8(vec: np.ndarray) -> Tuple[np.ndarray, float, int]:
    """Matches Dart SaraInt8Quantizer.quantize byte-for-byte."""
    vec_f = np.asarray(vec, dtype=np.float64)
    min_val = float(min(0.0, float(np.min(vec_f))))
    max_val = float(max(0.0, float(np.max(vec_f))))
    if min_val == 0.0 and max_val == 0.0:
        return np.zeros(vec_f.shape, dtype=np.int8), 1.0, 0
    scale = (max_val - min_val) / 255.0
    zero = int(max(-128, min(127, round(-128.0 - (min_val / scale)))))
    quantized = np.clip(np.rint(zero + (vec_f / scale)), -128, 127).astype(np.int8)
    return quantized, float(scale), zero


def dequantize_embedding_int8(
    vec_int8: np.ndarray, scale: float, zero: int
) -> np.ndarray:
    """Matches Dart SaraInt8Quantizer.dequantize."""
    return (vec_int8.astype(np.float64) - float(zero)) * float(scale)


def save_intent_labels(path: str | Path) -> None:
    with open(path, "w", encoding="utf-8") as f:
        json.dump(INTENT_LABELS, f, indent=2)
        f.write("\n")


def format_kb_node_text(node: dict) -> str:
    """Canonical English text representation of a KB node for symmetric encoding."""
    loc = (node.get("localized") or {}).get("en") or {}
    title = str(loc.get("title", "")).strip()
    concise = str(loc.get("summaryConcise", "")).strip()
    keywords = str(loc.get("keywordsSynonym", "")).strip()
    detailed = str(loc.get("bodyDetailed", "")).strip()
    parts = [p for p in (title, concise) if p]
    if keywords:
        parts.append(f"Topics: {keywords}")
    if detailed:
        parts.append(detailed)
    return " ".join(parts)
