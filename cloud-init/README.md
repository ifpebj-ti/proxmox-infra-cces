# Cloud-Init — Templates e Snippets para Proxmox

Scripts e arquivos para cloud-init no Proxmox.
Templates permitem clonar VMs pré-instaladas em segundos (sem instalar o SO manualmente).
Snippets vendor-data configuram pacotes automaticamente no primeiro boot (Docker, NVIDIA, etc.).

## O que é Cloud-Init?

Cloud-init é o padrão da indústria para inicialização de VMs em nuvem.
Na primeira boot, ele configura automaticamente:
- **Usuário** + chave SSH + sudo sem senha
- **Hostname** e timezone
- **Pacotes** (Docker, qemu-guest-agent, drivers NVIDIA, etc.)
- **Rede** (DHCP ou IP estático)

É o mesmo mecanismo usado pela AWS, Azure, GCP e DigitalOcean.

## Pré-requisitos

- Acesso **root** ao host Proxmox (via SSH ou console)
- Storage `local-zfs` disponível (ou outro, ajuste o parâmetro)
- Storage `datapool-templates` com conteúdo **Snippets** habilitado
- Conexão com a internet no Proxmox (para download da imagem)

## 1. Criar o Template (uma vez)

### Copie e execute no Proxmox

```bash
# Do admin, envie o script via SCP:
scp cloud-init/create-template.sh root@172.26.3.10:/tmp/

# Via SSH no Proxmox:
ssh root@172.26.3.10 "bash /tmp/create-template.sh"
```

O script suporta Ubuntu 24.04 e 26.04. Sem argumentos, mantém os padrões anteriores:

| Parâmetro | Padrão | Descrição |
|---|---|---|
| `TEMPLATE_ID` | 9000 | ID da VM/template no Proxmox |
| `TEMPLATE_NAME` | ubuntu-2404-cloud | Nome do template |
| `STORAGE` | local-zfs | Storage para o disco |
| `BRIDGE` | vmbr0 | Bridge de rede |

Para criar um template Ubuntu 26.04 em um ID livre no cluster:

```bash
ssh root@172.26.3.10 "bash /tmp/create-template.sh --ubuntu 26.04 --id 9001"
```

O ID padrão para 26.04 é `9001`, o nome é `ubuntu-2604-cloud` e a tag é `ubuntu-2604`. Confirme que o ID está livre; o script não substitui templates existentes. A opção `--id` é opcional e não pode ser combinada com o ID posicional.

Para customizar usando os argumentos posicionais existentes:

```bash
bash /tmp/create-template.sh 9001 meu-template local-zfs vmbr0
bash /tmp/create-template.sh --ubuntu 26.04 9002 ubuntu-2604-gpu local-zfs vmbr0
```

### O que o script faz

1. **Verifica** se o ID está disponível no cluster e baixa a imagem oficial Ubuntu Cloud da versão escolhida
2. **Confere o SHA-256** com o arquivo publicado pela Canonical; o download é temporário e não reutiliza arquivos parciais
3. **Cria uma VM** com configuração otimizada (q35, UEFI, VirtIO, QEMU Guest Agent)
4. **Importa** a cloud image como disco principal
5. **Adiciona** drive cloud-init (para configuração no primeiro boot)
6. **Converte** a VM em template (não pode ser ligada, apenas clonada)
7. **Cria role `TemplateCloneRole`** com `VM.Clone` + `VM.Audit` (se não existir)
8. **Concede ACL** nos grupos `researchers-external`, `researchers-internal` e `students` em `/vms/<ID>`
9. **Limpa** os arquivos temporários, inclusive em caso de erro

O checksum é obtido via HTTPS da Canonical, sem verificar a assinatura GPG do manifesto. A URL `release` acompanha a imagem publicada mais recente, portanto novas execuções podem produzir templates diferentes. Em caso de erro após criar a VM, o script não a remove automaticamente; inspecione o estado no Proxmox antes de qualquer limpeza manual.

Antes de usar o template 26.04 em produção, teste um clone com cloud-init, rede, SSH e QEMU Guest Agent. Teste também a disponibilidade do Docker e, para GPU, do driver definido em `vendor-data-gpu.yaml`.

## 2. Instalar os Snippets vendor-data (uma vez)

Os arquivos em `snippets/` contêm a configuração de pacotes que roda no primeiro boot de cada VM.

### Copie para o Proxmox

```bash
scp cloud-init/snippets/vendor-data-*.yaml root@172.26.3.10:/datapool/templates/snippets/
```

### Snippets disponíveis

| Arquivo | Uso | Conteúdo |
|---|---|---|
| `vendor-data-base.yaml` | VMs sem GPU | qemu-guest-agent + Docker Engine + Compose |
| `vendor-data-gpu.yaml` | VMs com GPU | Base + driver NVIDIA 590 + reboot automático |

### Referência no Terraform

No `.tfvars` do pesquisador:

```hcl
# VM sem GPU (padrão):
vendor_data_file_id = "datapool-templates:snippets/vendor-data-base.yaml"

# VM com GPU:
vendor_data_file_id = "datapool-templates:snippets/vendor-data-gpu.yaml"
```

## Usar com Terraform

Após criar o template e instalar os snippets, use o exemplo `terraform/examples/04-vm-cloud-init/`:

```bash
cd terraform/examples/04-vm-cloud-init/
cp terraform.tfvars.example terraform.tfvars
nano terraform.tfvars

terraform init
terraform apply
```

O pesquisador configura apenas: nome da VM, usuário, chave SSH e qual vendor-data usar.
**Nenhum acesso SSH ao host Proxmox** é necessário — tudo funciona via API.
Para usar o novo template, configure `template_id = 9001` (ou o ID escolhido) no `.tfvars`. Os exemplos existentes continuam apontando para 24.04 por padrão.

## Estrutura

```
cloud-init/
├── create-template.sh                ← Script para criar template no Proxmox (admin)
├── snippets/
│   ├── vendor-data-base.yaml         ← Vendor-data: Docker + qemu-guest-agent
│   └── vendor-data-gpu.yaml          ← Vendor-data: Docker + NVIDIA driver 590
└── README.md                         ← Este arquivo
```
