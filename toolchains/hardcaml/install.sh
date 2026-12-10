# Hardcaml (OCaml): opam (static binary) -> an OCaml switch in tools/opam -> hardcaml + ppx_hardcaml (+ dune).
# Needs gcc/make/patch/unzip/bzip2 and libgmp (zarith) on the system; opam's sandbox and depext are disabled.
set -euo pipefail
source "$(dirname "$0")/../../bin/env"
OPAM_VERSION=2.6.1
OCAML_VERSION=5.3.0   # hardcaml v0.17.1 needs >= 5.3.0.
HARDCAML_VERSION=v0.17.1
SWITCH=hardcaml
if [[ ! -x $A2A_TOOLS/bin/opam ]]; then
   a2a_fetch "https://github.com/ocaml/opam/releases/download/$OPAM_VERSION/opam-$OPAM_VERSION-x86_64-linux" "$A2A_TOOLS/bin/opam"
   chmod +x "$A2A_TOOLS/bin/opam"
fi
export OPAMYES=1 OPAMNODEPEXTS=1 OPAMCONFIRMLEVEL=unsafe-yes
[[ -d $OPAMROOT ]] || opam init --bare --disable-sandboxing -n
opam switch list -s | grep -qx "$SWITCH" || opam switch create "$SWITCH" "ocaml-base-compiler.$OCAML_VERSION" --no-switch
opam install --switch "$SWITCH" "hardcaml.$HARDCAML_VERSION" "ppx_hardcaml.$HARDCAML_VERSION" dune
