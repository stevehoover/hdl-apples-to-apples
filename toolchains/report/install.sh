# Python packages for the flow (not an HDL): bin/compare's LLM tokenizer (tiktoken, with its encoding cached in
# tools/), and bin/report's Vega-Lite rendering to SVG (vl-convert, self-contained) and Markdown to HTML.
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
a2a_pip "tiktoken==0.12.0" "vl-convert-python==1.9.0.post1" "markdown==3.11.4"
python -c 'import tiktoken; tiktoken.get_encoding("o200k_base")'  # (Downloads it into $TIKTOKEN_CACHE_DIR.)
