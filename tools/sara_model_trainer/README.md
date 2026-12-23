# GoalX Sara On-Device NLU Trainer (`goalx-sara-nlu-v1`)

Python 3.12 + PyTorch MPS pipeline for generating KB-grounded English training and evaluation corpora, fine-tuning the dual-head `goalx-sara-nlu-v1` encoder (384-d symmetric embedding + 20-class intent/tool routing), pruning WordPiece vocabulary, exporting a 2-input INT8 quantized ONNX bundle (`<= 60 MB`), and verifying pre-publish evaluation gates.

## Setup

```bash
cd tools/sara_model_trainer
uv venv .venv --python /opt/homebrew/bin/python3.12
uv pip install --python .venv/bin/python torch transformers onnx onnxruntime onnxscript scikit-learn "numpy<2.3" tqdm
```

## End-to-End Pipeline

```bash
# 1. Build curated 500+ query disjoint golden benchmark
.venv/bin/python build_golden_eval.py

# 2. Generate 30k-50k synthetic KB-grounded training/validation pairs (disjoint from golden)
.venv/bin/python generate_dataset.py

# 3. Train dual-head goalx-sara-nlu-v1 on Apple Silicon MPS
.venv/bin/python train.py --epochs 4 --batch-size 64

# 4. Prune WordPiece vocab, export 2-input FP32 ONNX, quantize to INT8 ONNX, emit parity fixture
.venv/bin/python prune_and_quantize.py

# 5. Export KB node INT8 embeddings + bundle manifest + goalx-sara-nlu-v1.zip
.venv/bin/python export_bundle.py

# 6. Verify all pre-publish gates on the quantized INT8 ONNX model
.venv/bin/python eval_gates.py
```
