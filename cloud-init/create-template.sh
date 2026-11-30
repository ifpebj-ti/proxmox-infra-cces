#!/usr/bin/env bash
# ============================================================================
# Cria template Ubuntu Cloud no Proxmox
# Execute no host Proxmox (via SSH ou console root)
#
# Uso:
#   bash create-template.sh [--ubuntu VERSÃO] [--id ID] [TEMPLATE_ID] [TEMPLATE_NAME] [STORAGE] [BRIDGE]
#
# Exemplos:
#   bash create-template.sh                          # Ubuntu 24.04, ID 9000
#   bash create-template.sh --ubuntu 26.04 --id 9001 # Ubuntu 26.04
#   bash create-template.sh 9001 ubuntu-2404-gpu     # Sintaxe anterior
# ============================================================================

set -euo pipefail

# Grupos que terão permissão de clonar o template (separados por espaço)
CLONE_GROUPS="researchers-external researchers-internal students"

usage() {
  cat <<EOF
Uso: $0 [--ubuntu VERSÃO] [--id ID] [TEMPLATE_ID] [TEMPLATE_NAME] [STORAGE] [BRIDGE]

Opções:
  --ubuntu VERSÃO  Ubuntu 24.04 (padrão) ou 26.04
  --id ID          ID do template (padrão: 9000 para 24.04; 9001 para 26.04)
  -h, --help       Mostra esta ajuda

Os argumentos posicionais existentes continuam disponíveis:
  TEMPLATE_ID      ID do template (não usar junto com --id)
  TEMPLATE_NAME    Nome do template (padrão: ubuntu-2404-cloud ou ubuntu-2604-cloud)
  STORAGE          Storage para discos (padrão: local-zfs)
  BRIDGE           Bridge de rede (padrão: vmbr0)

Exemplos:
  $0
  $0 --ubuntu 26.04 --id 9001
  $0 --ubuntu 26.04 9002 ubuntu-2604-gpu local-zfs vmbr0
  $0 9001 ubuntu-2404-gpu local-zfs vmbr0
EOF
}

UBUNTU_VERSION="24.04"
OPTION_ID=""
POSITIONAL=()
while (($#)); do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --ubuntu|--id)
      if (($# < 2)) || [[ -z "$2" || "$2" == --* ]]; then
        echo "ERRO: $1 exige um valor." >&2
        exit 1
      fi
      if [[ "$1" == "--ubuntu" ]]; then
        UBUNTU_VERSION="$2"
      else
        OPTION_ID="$2"
      fi
      shift 2
      ;;
    -*) echo "ERRO: opção desconhecida: $1" >&2; exit 1 ;;
    *) POSITIONAL+=("$1"); shift ;;
  esac
done

if ((${#POSITIONAL[@]} > 4)); then
  echo "ERRO: argumentos posicionais em excesso." >&2
  exit 1
fi
if [[ -n "$OPTION_ID" && -n "${POSITIONAL[0]:-}" ]]; then
  echo "ERRO: informe o ID por --id ou como primeiro argumento, não ambos." >&2
  exit 1
fi

case "$UBUNTU_VERSION" in
  24.04) DEFAULT_ID=9000; VERSION_TAG=2404 ;;
  26.04) DEFAULT_ID=9001; VERSION_TAG=2604 ;;
  *) echo "ERRO: Ubuntu $UBUNTU_VERSION não suportado. Use 24.04 ou 26.04." >&2; exit 1 ;;
esac

TEMPLATE_ID="${OPTION_ID:-${POSITIONAL[0]:-$DEFAULT_ID}}"
TEMPLATE_NAME="${POSITIONAL[1]:-ubuntu-${VERSION_TAG}-cloud}"
STORAGE="${POSITIONAL[2]:-local-zfs}"
BRIDGE="${POSITIONAL[3]:-vmbr0}"
if [[ ! "$TEMPLATE_ID" =~ ^[0-9]{1,9}$ ]] || ((10#$TEMPLATE_ID < 100)); then
  echo "ERRO: ID deve ser um número entre 100 e 999999999." >&2
  exit 1
fi

IMAGE_NAME="ubuntu-${UBUNTU_VERSION}-server-cloudimg-amd64.img"
IMAGE_BASE_URL="https://cloud-images.ubuntu.com/releases/${UBUNTU_VERSION}/release"
IMAGE_URL="${IMAGE_BASE_URL}/${IMAGE_NAME}"

echo "═══════════════════════════════════════════════════════════════"
echo "  Criando template Ubuntu ${UBUNTU_VERSION} Cloud"
echo "═══════════════════════════════════════════════════════════════"
echo "  ID:      ${TEMPLATE_ID}"
echo "  Nome:    ${TEMPLATE_NAME}"
echo "  Storage: ${STORAGE}"
echo "  Bridge:  ${BRIDGE}"
echo "  Imagem:  ${IMAGE_URL}"
echo "═══════════════════════════════════════════════════════════════"
echo ""

# ── 1. Verificar disponibilidade do ID no cluster ──
if ! pvesh get /cluster/nextid --vmid "${TEMPLATE_ID}" >/dev/null; then
  echo "ERRO: não foi possível confirmar que o ID ${TEMPLATE_ID} está livre no cluster." >&2
  exit 1
fi

# ── 2. Baixar e verificar a cloud image ──
TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/ubuntu-template.XXXXXXXX")"
IMAGE_FILE="${TEMP_DIR}/${IMAGE_NAME}"
CHECKSUM_FILE="${TEMP_DIR}/SHA256SUMS"
cleanup() {
  rm -f -- "${IMAGE_FILE}" "${CHECKSUM_FILE}"
  rmdir -- "${TEMP_DIR}"
}
trap cleanup EXIT

echo ">> Baixando Ubuntu ${UBUNTU_VERSION} Cloud Image..."
wget -q --show-progress -O "${IMAGE_FILE}" "${IMAGE_URL}"
wget -q -O "${CHECKSUM_FILE}" "${IMAGE_BASE_URL}/SHA256SUMS"
CHECKSUM="$(awk -v file="${IMAGE_NAME}" '$2 == "*" file || $2 == file { print $1 }' "${CHECKSUM_FILE}")"
if [[ ! "$CHECKSUM" =~ ^[[:xdigit:]]{64}$ ]]; then
  echo "ERRO: checksum oficial da imagem não encontrado ou inválido." >&2
  exit 1
fi
echo ">> Verificando SHA-256..."
printf '%s  %s\n' "${CHECKSUM}" "${IMAGE_FILE}" | sha256sum -c -

# ── 3. Criar VM base ──
echo ">> Criando VM base..."
qm create "${TEMPLATE_ID}" \
  --name "${TEMPLATE_NAME}" \
  --ostype l26 \
  --machine q35 \
  --bios ovmf \
  --cpu host \
  --cores 2 \
  --memory 2048 \
  --net0 "virtio,bridge=${BRIDGE}" \
  --scsihw virtio-scsi-single \
  --agent enabled=1 \
  --tags "cloud-template,ubuntu-${VERSION_TAG}"

# ── 4. Adicionar EFI disk ──
echo ">> Adicionando EFI disk..."
qm set "${TEMPLATE_ID}" --efidisk0 "${STORAGE}:1,efitype=4m"

# ── 5. Importar cloud image como disco ──
echo ">> Importando cloud image como disco (pode demorar)..."
qm set "${TEMPLATE_ID}" --scsi0 "${STORAGE}:0,import-from=${IMAGE_FILE},iothread=1,discard=on"

# ── 6. Adicionar drive cloud-init ──
echo ">> Adicionando drive cloud-init..."
qm set "${TEMPLATE_ID}" --ide2 "${STORAGE}:cloudinit"

# ── 7. Boot order ──
echo ">> Configurando boot order..."
qm set "${TEMPLATE_ID}" --boot order=scsi0

# ── 8. Serial console (útil para debug) ──
echo ">> Adicionando serial console..."
qm set "${TEMPLATE_ID}" --serial0 socket

# ── 9. Converter para template ──
echo ">> Convertendo para template..."
qm template "${TEMPLATE_ID}"

# ── 10. Criar role TemplateCloneRole (se não existir) ──
if pveum role list --output-format json 2>/dev/null | grep -q '"roleid":"TemplateCloneRole"'; then
  echo ">> Role TemplateCloneRole já existe, pulando..."
else
  echo ">> Criando role TemplateCloneRole (VM.Clone + VM.Audit)..."
  pveum role add TemplateCloneRole --privs "VM.Clone VM.Audit"
fi

# ── 11. Conceder permissão de clone aos grupos ──
for group in ${CLONE_GROUPS}; do
  echo ">> Concedendo TemplateCloneRole ao grupo '${group}' em /vms/${TEMPLATE_ID}..."
  pveum acl modify "/vms/${TEMPLATE_ID}" --roles TemplateCloneRole --groups "${group}"
done

echo ""
echo "═══════════════════════════════════════════════════════════════"
echo "  ✓ Template criado com sucesso!"
echo "═══════════════════════════════════════════════════════════════"
echo "  ID:     ${TEMPLATE_ID}"
echo "  Nome:   ${TEMPLATE_NAME}"
echo "  Tags:   cloud-template, ubuntu-${VERSION_TAG}"
echo "  ACL:    TemplateCloneRole → ${CLONE_GROUPS}"
echo ""
echo "  No Terraform, use:"
echo "    template_id = ${TEMPLATE_ID}"
echo "    template_name = \"${TEMPLATE_NAME}\""
echo "═══════════════════════════════════════════════════════════════"
