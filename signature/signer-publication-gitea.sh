#!/usr/bin/env bash
# =====================================================================
#  Signe une publication Gitea de NAS Manager (vX.Y.Z), apres la CI
#  (.gitea/workflows/nas-manager.yml). Equivalent Gitea de signer-publication.sh.
#  A lancer sur la machine qui garde la cle privee (jamais sur Gitea) :
#      signature/signer-publication-gitea.sh 1.8.0
#  1. Verifie que la CI du commit de l'etiquette a reussi et que la Release a ete
#     creee par la CI (utilisateur gitea-actions), pas a la main.
#  2. Ecrit signatures.txt (« nas-manager X.Y.Z » + empreinte SHA-256 de chaque fichier),
#     le signe (signatures.txt.sig, ed25519, base64) et ajoute les deux a la Release.
#  NAS Manager et « tui installer » refusent une version sans liste signee valide.
#  A relancer si la CI republie la meme version (fichiers remplaces = signature retiree).
#  Cle : $NAS_SIGNATURE_CLE, par defaut ~/.config/scripts_claude/signature-ed25519.pem
#  Jeton Gitea (envoi des fichiers) : $GITEA_TOKEN_FILE, par defaut ~/.config/gitea/token
# =====================================================================
set -euo pipefail
GITEA="${NAS_GITEA:-https://git.cloudcaradoc.com}"
REPO="cmathias/scripts_claude"
API="$GITEA/api/v1/repos/$REPO"
ICI="$(cd "$(dirname "$0")" && pwd)"
CLE="${NAS_SIGNATURE_CLE:-$HOME/.config/scripts_claude/signature-ed25519.pem}"
JETON="${GITEA_TOKEN_FILE:-$HOME/.config/gitea/token}"
FICHIERS=(nas-manager.exe nas-manager-tui-x86_64 nas-manager-tui-aarch64 nas-manager-tui-armv7)

die() { echo "ERREUR : $*" >&2; exit 1; }
[ $# -eq 1 ] || die "usage : $0 <version>   (ex. 1.8.0)"
v="${1#v}"; tag="v$v"
[ -f "$CLE" ] || die "cle privee introuvable : $CLE"
[ -f "$JETON" ] || die "jeton Gitea introuvable : $JETON"
command -v curl >/dev/null && command -v openssl >/dev/null && command -v python3 >/dev/null \
  || die "curl, openssl et python3 sont necessaires."
get() { curl -fsS -H "Authorization: token $(cat "$JETON")" "$@"; }
# json <expression python sur d> : lit le JSON sur l'entree standard
json() { python3 -I -c "import json,sys; d=json.load(sys.stdin); r=$1
print('\n'.join(map(str, r)) if isinstance(r, list) else r)"; }

# 1. CI reussie pour le commit de l'etiquette
sha=$(get "$API/tags/$tag" | json "d['commit']['sha']") || die "etiquette $tag introuvable."
etats=$(get "$API/actions/tasks?limit=50" | json "[t['status'] for t in d['workflow_runs'] if t['head_sha'] == '$sha']")
[ -n "$etats" ] || die "aucune CI pour le commit ${sha:0:7}."
if grep -qvx success <<< "$etats"; then
  grep -qE 'running|waiting|blocked' <<< "$etats" && die "une CI tourne encore pour ${sha:0:7} : attendre la fin."
  die "CI du commit ${sha:0:7} en echec (corriger, puis relancer)."
fi

# Release creee par la CI
rel=$(get "$API/releases/tags/$tag") || die "Release $tag introuvable."
id=$(json "d['id']" <<< "$rel")
par=$(json "d['author']['login']" <<< "$rel")
[ "$par" = gitea-actions ] || die "Release $tag creee par « $par », pas par la CI : signature refusee."
assets=$(json "[f\"{a['id']} {a['name']} {a['browser_download_url']}\" for a in d['assets']]" <<< "$rel")

# 2. liste des empreintes, signature, controle, envoi
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
for f in "${FICHIERS[@]}"; do
  url=$(awk -v f="$f" '$2 == f {print $3}' <<< "$assets")
  [ -n "$url" ] || die "$f absent de la Release $tag."
  curl -fsSL -o "$tmp/$f" "$url" || die "telechargement de $f impossible."
done
{ echo "nas-manager $v"; (cd "$tmp" && sha256sum "${FICHIERS[@]}"); } > "$tmp/signatures.txt"
openssl pkeyutl -sign -inkey "$CLE" -rawin -in "$tmp/signatures.txt" -out "$tmp/sig.bin"
openssl base64 -A -in "$tmp/sig.bin" > "$tmp/signatures.txt.sig"; echo >> "$tmp/signatures.txt.sig"
openssl pkeyutl -verify -pubin -inkey "$ICI/cle-publique.pem" -rawin -in "$tmp/signatures.txt" -sigfile "$tmp/sig.bin" >/dev/null \
  || die "la cle privee ne correspond pas a signature/cle-publique.pem."
for f in signatures.txt signatures.txt.sig; do
  ancien=$(awk -v f="$f" '$2 == f {print $1}' <<< "$assets")
  [ -z "$ancien" ] || get -X DELETE "$API/releases/$id/assets/$ancien"
  get -X POST -F "attachment=@$tmp/$f" "$API/releases/$id/assets?name=$f" >/dev/null
done
cat "$tmp/signatures.txt"
echo "Publication $tag signee (commit ${sha:0:7})."
