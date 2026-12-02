# Reprodução 02: máquina virtual e ferramentas

Guia da VM usada nos experimentos 2 a 5 do README (injetores, calibração, nova medição de referência e avaliação). A
fonte é `docs/runbook-vm-hyperv.md` (junho, focado no F3), atualizada com o estado da VM na avaliação de novembro
(`ambiente.md` e bloco de abertura da campanha, resumidos em `docs/relatorio-tecnico-final/02-arquitetura-e-ambiente.md`,
seção 2.9).

## 1. Configuração de referência

| Item | Valor usado |
|---|---|
| Hipervisor | Hyper-V, geração 2, *Secure Boot* com o modelo `MicrosoftUEFICertificateAuthority` |
| Sistema | Ubuntu Server 24.04 LTS, *kernel* `6.8.0-147-generic` retido |
| CPU e memória | 4 vCPU; 8 GB fixos (memória dinâmica desligada); 7940 MB visíveis; *swap* de 4 GB |
| Disco | VHDX dinâmico de 40 GB; volume lógico raiz de 34 GB depois de duas ampliações |
| Rede | *Default Switch* (NAT); o IP muda a cada reinício |
| Contêineres | Podman 4.9.3 *rootful*, netavark, `podman-compose` 1.0.6 |
| Hospedeiro | Windows 11 Pro, Intel Core i5-14600KF (14 núcleos, 20 *threads*), cerca de 32 GB, SSD NVMe de 512 GB |

## 2. Hyper-V (PowerShell como administrador)

Conferir se o Hyper-V está ativo. Se `Get-VM` falhar por falta do recurso, habilitar e reiniciar o Windows:

```powershell
Get-Service vmms | Select-Object Name, Status
Get-VM
# se o recurso não existir:
Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V -All
Restart-Computer
```

Criar a VM. Ajuste `$iso` para a imagem do Ubuntu Server 24.04 baixada e conferida pelo `SHA256SUMS` publicado com
ela:

```powershell
$nome = "tcc-repro"   # a VM original se chamava tcc-f3; numa máquina que ainda a tenha, não reutilize nome nem pasta
$iso  = "C:\caminho\ubuntu-24.04-live-server-amd64.iso"   # AJUSTAR
$vhd  = "C:\Hyper-V\$nome\$nome.vhdx"
New-VM -Name $nome -Generation 2 -MemoryStartupBytes 8GB -NewVHDPath $vhd -NewVHDSizeBytes 40GB -SwitchName "Default Switch"
Set-VMProcessor -VMName $nome -Count 4
Set-VMMemory -VMName $nome -DynamicMemoryEnabled $false -StartupBytes 8GB
Add-VMDvdDrive -VMName $nome -Path $iso
Set-VMFirmware -VMName $nome -EnableSecureBoot On -SecureBootTemplate "MicrosoftUEFICertificateAuthority"
Set-VMFirmware -VMName $nome -FirstBootDevice (Get-VMDvdDrive -VMName $nome)
Set-VM -Name $nome -AutomaticStopAction ShutDown -AutomaticStartAction StartIfRunning
Start-VM -Name $nome
vmconnect.exe localhost $nome
```

Depois da instalação, tirar a ISO e reiniciar:

```powershell
Set-VMDvdDrive -VMName $nome -Path $null
Restart-VM -Name $nome -Force
```

Pontos de controle (*checkpoints*): a VM da avaliação tinha um, e as escritas iam para um AVHDX que crescia
(`docs/plano-execucao-continua-2026-11-04.md`). Numa VM nova, prefira não ter nenhum durante as campanhas
(`Set-VM -Name $nome -AutomaticCheckpointsEnabled $false`; `Get-VMSnapshot $nome` deve voltar vazio). A decisão é
de quem reproduz; registre-a.

### 2.1 Ajustes do hospedeiro Windows antes das campanhas

O SSD do hospedeiro travou o disco virtual da VM várias vezes (origem do critério h4). Antes das campanhas foram
aplicadas as mitigações M1, M3 e M4 (`docs/decisoes-tecnicas.md`, P-2 da V-S7r) e parado o indexador de busca.
Comandos em PowerShell como administrador (os nomes são os do Windows; os valores, os registrados):

```powershell
powercfg /setacvalueindex SCHEME_CURRENT SUB_PCIEXPRESS ASPM 0     # M1: ASPM desligado na tomada
powercfg /setactive SCHEME_CURRENT
powercfg /qh SCHEME_CURRENT SUB_PCIEXPRESS ASPM                    # conferir: índice AC = 0
Optimize-Volume -DriveLetter C -ReTrim -Verbose                    # M3: ReTrim do SSD
Add-MpPreference -ExclusionPath C:\Hyper-V                         # M4: arquivos da VM fora do antivírus
Get-MpPreference | Select-Object -ExpandProperty ExclusionPath
Stop-Service WSearch; Set-Service WSearch -StartupType Disabled    # indexador de busca
```

Durante a medição o hospedeiro ficava em silêncio (perfil H0): sem TLC, Maven, contêineres locais, cópias grandes ou
`git`, e com os aplicativos do usuário fechados (`docs/relatorio-tecnico-final/02-arquitetura-e-ambiente.md`, 2.9.1).

## 3. Instalação do Ubuntu Server 24.04

- Usuário com `sudo`; marcar "Install OpenSSH server".
- Rede por DHCP da *Default Switch*.
- **Nenhum *snap*** na tela "Featured Server Snaps". O `microk8s`, marcado por engano em junho, trouxe interfaces de
  rede (Calico, vxlan) que poluem a medição e teve de ser removido.
- Disco com LVM: o instalador pode deixar parte do grupo de volumes livre. Use o disco inteiro na tela de
  armazenamento, ou estenda depois (passo 4).

## 4. Preparação dentro da VM

```bash
sudo apt update && sudo apt -y upgrade
# se o upgrade trouxe outro kernel: sudo reboot, e seguir depois do reinício
sudo apt install -y git curl tmux openjdk-17-jdk maven python3 python3-venv python-is-python3 \
  podman podman-compose netavark aardvark-dns iproute2 iputils-ping util-linux \
  linux-modules-extra-$(uname -r)

# volume raiz com o disco inteiro (nomes padrão do instalador)
sudo vgs; sudo lvs
sudo lvextend -r -l +100%FREE /dev/ubuntu-vg/ubuntu-lv
df -h /

# sudo sem senha (o orquestrador exige 'sudo -n true')
echo "$(id -un) ALL=(ALL) NOPASSWD: ALL" | sudo tee /etc/sudoers.d/tcc && sudo chmod 440 /etc/sudoers.d/tcc
sudo -n true && echo "sudo sem senha ok"

# antes das campanhas: sem atualização automática e com o kernel retido (estado da VM da avaliação)
sudo systemctl disable --now unattended-upgrades apt-daily-upgrade.timer
sudo apt-mark hold linux-generic linux-image-generic linux-headers-generic \
  linux-image-$(uname -r) linux-modules-$(uname -r) linux-modules-extra-$(uname -r) linux-headers-$(uname -r)
apt-mark showhold
```

### 4.1 Rede do Podman *rootful*

Os nós se encontram pelo nome (`isn1`, `isn2`, `isn3` no TCPPING de `cluster/jgroups-tcp.xml`), então a rede precisa de
DNS entre contêineres. Em junho, o Podman *rootful* veio com o *backend* CNI, sem DNS, e o *cluster* ficou com um nó
só. O conserto foi o netavark com o aardvark-dns:

```bash
sudo podman info --format '{{.Host.NetworkBackend}}'     # esperado: netavark
```

Se aparecer `cni`, acrescente ao `/etc/containers/containers.conf` (crie o arquivo se não existir):

```
[network]
network_backend = "netavark"
```

e, numa VM ainda sem contêineres nem imagens, rode `sudo podman system reset --force` e confira de novo. Esse
procedimento é o de junho; a versão do netavark da VM original não foi registrada (**a confirmar na VM**).

### 4.2 Portão do `netem` (decisivo)

```bash
sudo modprobe sch_netem && lsmod | grep sch_netem
ip -br link
IF=$(ip route show default | awk '{print $5; exit}'); echo "interface da VM: $IF"
sudo tc qdisc add dev "$IF" root netem delay 20ms 13ms distribution normal && \
  sudo tc qdisc show dev "$IF" && sudo tc qdisc del dev "$IF" root
```

Esperado: o `add` é aceito, o `show` lista o `netem` e o `del` limpa. A distribuição `normal` usa a tabela
`normal.dist` do pacote `iproute2`. Se o `add` falhar com `Specified qdisc kind is unknown`, o
`linux-modules-extra` não casa com `uname -r`: reinstale e reinicie. Sem esse passo, F3 e F4 não rodam.

### 4.3 Clone

```bash
git clone https://github.com/franpgn/tcc-verificacao-formal-invariantes-sessao.git ~/tcc
cd ~/tcc && git log -1 --format='%h %s'                  # ponta de main
git merge-base --is-ancestor pratica-final-2026-11-11 HEAD && echo "contém a tag pratica-final-2026-11-11"
grep -rlI $'\r' scripts spec cluster analysis || echo "sem CR"
```

O `.gitattributes` garante LF também num *checkout* no Windows; clonar dentro da VM continua sendo o caminho mais
simples. Não use `--depth`.

### 4.4 Acesso pelo hospedeiro

As VMs do trabalho foram operadas do Git Bash do hospedeiro por SSH com uma chave ed25519 própria, sem senha
(`BatchMode=yes`), com `HostKeyAlias` fixo porque o IP da *Default Switch* muda a cada reinício, e o IP achado pelo MAC
da VM (`Get-NetNeighbor -LinkLayerAddress <MAC>`). Os comandos estão no passo 3 de `docs/checklist-vm-nova.md`. Com o
`sudo` sem senha da seção 4, todo o resto roda pelo SSH; só os GO das campanhas precisam de um terminal (`tmux` na VM).

## 5. Notas para outros hipervisores

As exigências são as mesmas: Ubuntu Server 24.04 com o kernel `generic`, 4 vCPU, 8 GB fixos, disco de 40 GB, o
`sch_netem` aceito no portão 4.2 e acesso à internet para `apt`, Maven e a imagem do Infinispan.

- **VirtualBox.** Rede em NAT (com encaminhamento de porta para o SSH) ou em modo *bridge*. A memória de uma VM
  VirtualBox já é fixa. A interface costuma ser `enp0s3`. No Windows com o Hyper-V ligado, o VirtualBox roda sobre a
  plataforma do Hyper-V, com desempenho e relógio piores; para medir, prefira um só hipervisor.
- **KVM/virt-manager.** Rede `default` (NAT) ou ponte. Memória fixa: memória atual igual à máxima e sem *balloon*
  (`virsh edit <vm>` com `<memballoon model='none'/>`). CPU `host-passthrough`. A interface costuma ser `enp1s0`, e o
  disco *virtio* aparece como `vda`: o amostrador h4 precisa de `--disco vda`.
- Em qualquer caso, a interface **dentro** dos contêineres continua `eth0` (rede *bridge* do Podman). Confira com
  `sudo nsenter -t "$(sudo podman inspect -f '{{.State.Pid}}' isn3)" -n ip -br link` depois de subir o *cluster*.
- Em modo *bridge* a VM fica visível na rede local. As credenciais do Infinispan são as padrão de laboratório; não
  deixe as portas 11222 a 11224 acessíveis de fora.
