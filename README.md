# Inova Tech OS

Lubuntu 24.04 remasterizada para **PCs em modo quiosque** das lojas. Depois de instalada, o PC
liga direto no usuário `quiosque` e abre o **agente do quiosque**, que se pareia com o
TV'sWEB (aba **Quiosques**) e mantém aberta a aplicação enviada pelo painel (site no Google
Chrome em modo quiosque ou um programa, como o **mosaico de câmeras das telas de
inibição**). O código do agente está em
[`../tvsweb-staging/kiosk-agent/`](../tvsweb-staging/kiosk-agent/README.md).

**ISO atual (2026-11-29):** agente **1.2.0** (endereço do servidor digitável na tela, F2) e
mosaico **1.1.1** (aviso de queda de câmera). Servidor padrão: TV'sWEB de **teste**
(`http://192.168.10.5:8088/tv`); para produção digite `http://192.168.10.5/tv` no F2
antes de parear. Testada numa VM VirtualBox do notebook (rede pela OpenVPN): pareamento,
mosaico do DVRweb v2 e troca de servidor. Baixar pela tailnet:

```powershell
scp usuario@100.64.0.10:/srv/inova-tech/inovatech-SO/out/inovatech-os.iso "$HOME\Downloads\"
```

ISOs anteriores ficam em `out/` com a data no nome (`inovatech-os_<data>_<o que mudou>.iso`).

```
inovatech-SO/
├── VERSION          versão do Inova Tech OS (vai para /etc/inovatech/VERSION e o PRETTY_NAME)
├── build-iso.sh     remaster reproduzível: iso-base/*.iso -> out/inovatech-os.iso
├── test-vm.sh       testa a ISO numa VM (QEMU, KVM)
├── live/            boot em UEFI teimosa: inovatech-fix-grub, inovatech-grub-install,
│                    inovatech-efi-fallback, gancho do apt, ícone do live e o passo do Calamares
├── iso-base/        ISO original da Lubuntu 24.04.x (não vai para o git)
├── out/             ISO gerada + .sha256 (+ disco e monitor da VM de teste)
└── work/            área temporária do build (apagada no fim; KEEP_WORK=1 mantém)
```

## O que a imagem tem

- Tudo da Lubuntu 24.04 (o instalador Calamares e a área de trabalho LXQt continuam lá
  para o administrador), mais: **Openbox**, **unclutter** (esconde o cursor parado),
  **Google Chrome** (repositório oficial do Google, atualiza pelo apt) e o agente em
  `/opt/inovatech/kiosk-agent`.
- Usuário **`quiosque`**: sem senha (senha travada, só entra pelo autologin), sem sudo,
  **criado no primeiro boot** (não vem dentro da imagem: com qualquer usuário UID 1000–59999 no
  `/etc/passwd` o live da Ubuntu não cria o usuário dele e a sessão ao vivo não abre). Sessão própria "Inova Tech OS (quiosque)" = só Openbox, sem área de trabalho, painel,
  menu ou atalho. Toda janela abre em tela cheia sem borda.
- **Autologin:** o serviço `inovatech-autologin` roda antes do SDDM a cada boot, cria o
  `quiosque` se faltar e grava `User=quiosque` / `Session=inovatech-kiosk` em `/etc/sddm.conf`
  (o instalador escreve o próprio autologin ali; este ganha sempre). No live ele só age na
  entrada "Testar o quiosque" (reconhece o live por `/rofs`), e ali também carrega o perfil
  AppArmor do Chrome, que a Ubuntu não carrega no live (sem ele o sandbox do Chrome é barrado).
- Agente como serviço do usuário (`systemd --user`), logs no journald.
- **Mosaico de câmeras ao vivo** (Aplicação nativa do TV'sWEB): `mpv` + drivers de vídeo por
  hardware (`intel-media-va-driver`, `i965-va-driver`, `mesa-va-drivers`, `vainfo`) e o
  visualizador em `/opt/inovatech/kiosk-mosaic` (`/usr/local/bin/inovatech-mosaico`). Ver
  [`../tvsweb-staging/kiosk-mosaic/`](../tvsweb-staging/kiosk-mosaic/README.md).
- **Boot em UEFI teimosa** (mini PCs Elgin): ver a seção
  [Boot em mini PCs / UEFI teimosa](#boot-em-mini-pcs--uefi-teimosa).
- Políticas do Chrome (`/etc/opt/chrome/policies/managed/inovatech.json`): sem login no
  Google, sync, gerenciador de senhas, tradução, DevTools, downloads nem extensões.
- Marca: `PRETTY_NAME="Inova Tech OS 1.0.0 (Ubuntu 24.04.3 LTS)"`, `/etc/issue`, nomes no
  instalador e menu do GRUB da ISO. **Não** mexi no nome do GRUB instalado nem no
  `bootloaderEntryName` do Calamares: eles definem a pasta EFI (`EFI/ubuntu`) que o
  Secure Boot espera.

## Gerar a ISO (script, reproduzível)

```bash
cd /srv/inova-tech/inovatech-SO
./build-iso.sh
```

- Sem root, o script roda **dentro de um container Docker** (`ubuntu:24.04 --privileged`, só
  para poder montar `/proc` e `/dev` no chroot): não precisa de sudo nem de `xorriso` no
  servidor. Com `sudo ./build-iso.sh` roda direto no host (precisa de `squashfs-tools` e
  `xorriso`; instala se faltar).
- Precisa de ~20 GB livres e de internet (pacotes do Ubuntu e o Chrome). Leva ~7 min neste
  servidor (a ISO original usa gzip; o script mantém a mesma compressão).
- Etapas: extrai `casper/filesystem.squashfs` → chroot → `kiosk-agent/install.sh --pacotes`
  → marca → **valida no chroot** (pacotes, Chrome no PATH, SDDM, nenhum usuário UID
  1000–59999 na imagem, criação do quiosque no boot, agente compila e acha o Chrome, XML do
  Openbox, serviço e autologin habilitados, detecção do live, perfil AppArmor do Chrome,
  `apt update` com o repositório do Google)
  → `mksquashfs` → novo `grub.cfg`/`loopback.cfg`/`md5sum.txt` → `xorriso` reaproveitando o
  boot BIOS+UEFI da ISO original (`-boot_image any replay`) → **valida a ISO** (El Torito
  BIOS e UEFI, squashfs novo, assinatura `.gpg` antiga removida, menu, agente dentro da
  imagem, `machine-id` vazio).
- Saída: `out/inovatech-os.iso` e `out/inovatech-os.iso.sha256`.
- Outra ISO base: `BASE_ISO=/caminho/lubuntu-24.04.x.iso ./build-iso.sh`. Outro agente:
  `AGENT_DIR=/caminho/kiosk-agent`.

O `machine-id` sai vazio de propósito: cada PC gera o seu na instalação, e o `device_id` do
agente vem dele. Uma imagem clonada com o mesmo `machine-id` faria PCs diferentes parecerem
o mesmo no pareamento.

### Alternativa manual: Cubic (para quem prefere ver o primeiro build)

[Cubic](https://github.com/PJ-Singh-001/Cubic) faz o mesmo remaster com interface gráfica,
num Ubuntu com área de trabalho:

1. `sudo apt-add-repository universe && sudo apt-add-repository ppa:cubic-wizard/release && sudo apt install cubic`
2. Abra o Cubic, escolha uma pasta de projeto e a ISO `lubuntu-24.04.x-desktop-amd64.iso`.
3. No terminal do chroot do Cubic, copie a pasta `kiosk-agent` para dentro (botão de
   copiar arquivos do Cubic, ou arraste para a janela) e rode:
   ```bash
   cd /root/kiosk-agent && ./install.sh --pacotes
   sed -i 's/^PRETTY_NAME=.*/PRETTY_NAME="Inova Tech OS 1.0.0 (Ubuntu 24.04.3 LTS)"/' /usr/lib/os-release
   apt-get clean && rm -rf /root/kiosk-agent && : > /etc/machine-id
   ```
4. Avance pelas telas de pacotes (não remova nada) e de kernel (mantenha o atual).
5. Na tela de boot do Cubic, edite as entradas do GRUB: renomeie para "Instalar o Inova Tech OS
   neste PC" e crie uma cópia "Testar o quiosque sem instalar" com `inovatech.kiosk=1` antes do
   `---` (veja o `grub.cfg` em `build-iso.sh`).
6. Gere a ISO (compressão gzip é mais rápida; xz deixa menor).

O script faz exatamente isso, sem cliques e sempre igual. Use o Cubic só para explorar.

## Testar numa VM (QEMU)

```bash
./test-vm.sh              # boota a ISO, menu do GRUB
./test-vm.sh --instalar   # ISO + disco virtual de 20 GB (out/vm-disco.qcow2)
./test-vm.sh --disco      # só o disco instalado: o "primeiro boot" de verdade
UEFI=1 ./test-vm.sh       # firmware UEFI em vez de BIOS
MEM=1536 ./test-vm.sh     # simular um PC mais fraco
```

- Com display (área de trabalho) abre uma janela; neste servidor (sem display) a tela sai por
  **VNC em 127.0.0.1:5900**. De outro PC: `ssh -L 5900:127.0.0.1:5900 usuario@servidor` e um
  cliente VNC (Remmina, TigerVNC) em `localhost:5900`.
- Sem acesso ao `/dev/kvm`, o script roda o QEMU num container com o KVM do host (imagem
  `inovatech-qemu:local`, criada na primeira vez).
- Rede em NAT: a VM fala com o servidor pelo IP da rede local (`192.168.10.5:8088`), igual a
  um PC de verdade.

Roteiro:

1. **Teste rápido sem instalar:** no menu escolha **"Testar o quiosque sem instalar"**. Em
   ~1 min aparece a tela de pareamento com o código. No painel (`http://192.168.10.5:8088/tv/`
   → Quiosques → **+ Parear quiosque**) digite o código. A tela vira "Sem carga"; envie uma
   carga (Aplicações → uma web) e o Chrome abre em tela cheia em até 30 s. (No live o token
   fica na memória: some ao desligar.)
2. **Instalação:** `./test-vm.sh --instalar` → **"Instalar o Inova Tech OS neste PC"** → ícone
   *Install* na área de trabalho → Calamares: idioma, teclado, "Apagar disco", e o
   **usuário administrador** (este é o técnico, com sudo; o `quiosque` é criado sozinho no
   primeiro boot). "Entrar automaticamente" tanto faz: o autologin do quiosque ganha.
3. **Primeiro boot:** feche a VM e rode `./test-vm.sh --disco` (com `UEFI=1` se instalou em
   UEFI; apagar `out/vm-uefi-vars.fd` antes zera a NVRAM, como uma placa teimosa). O PC entra direto no
   quiosque e mostra o código de pareamento. Pareie, envie carga, reinicie: o token fica em
   `/etc/inovatech/token` e ele volta direto para a aplicação.
4. **Técnico:** `Ctrl+Alt+Shift+T` abre um terminal por cima. `su - <admin>` para virar o
   administrador. Logs: `journalctl --user -u inovatech-kiosk-agent -f` (como quiosque).

O que já foi conferido nesta VM (2026-11-05): menu do GRUB; "Instalar" abre a sessão ao vivo
com o instalador; "Testar o quiosque" chega sozinho ao código de pareamento; pareamento →
tela "Sem carga" → carga web abrindo no Chrome em tela cheia ("Rodando" no painel);
re-pareamento mantendo a carga; revogar → volta ao pareamento; atalho do técnico (terminal
como quiosque, `sudo` pede senha). Em 2026-11-07, em UEFI: instalação pelo Calamares e
primeiro boot do disco direto na tela de pareamento, também com a NVRAM recusando (ver
[Boot em mini PCs / UEFI teimosa](#boot-em-mini-pcs--uefi-teimosa)). **Falta:** um PC real
(Elgin) e Secure Boot ligado.

Em 2026-11-28/29, numa VM **VirtualBox** do notebook (NAT pela OpenVPN da empresa): ISO
instalada, pareada com o TV'sWEB de teste, mosaico do DVRweb v2 com atraso abaixo de 1 s,
tela de "Reconectando" ao derrubar a VPN e, na ISO de 29/11, troca de servidor pelo F2.
Ainda falta o teste num **Dell OptiPlex 3000 Thin Client** (Pentium N6005, 4 GB, SSD SATA),
o PC das telas de inibição.

## Testar num PC fraco de verdade

1. Grave a ISO num pendrive (≥ 8 GB): `sudo dd if=out/inovatech-os.iso of=/dev/sdX bs=4M status=progress oflag=sync`
   (confira o `/dev/sdX` com `lsblk`!), ou Balena Etcher / Rufus (modo DD) / Ventoy.
2. No PC: boot pelo pendrive (F12/F8/Esc, depende da placa). A ISO tem boot BIOS e UEFI
   (os da Lubuntu, reaproveitados sem mudança). Secure Boot: shim, GRUB e kernel assinados da
   Ubuntu estão intactos, então deve funcionar, mas não testei.
3. Primeiro **"Testar o quiosque sem instalar"** para ver vídeo, rede e Chrome nesse hardware.
   Tela preta ou travando: use as entradas "(modo seguro, nomodeset)".
4. Instale ("Instalar o Inova Tech OS neste PC") como no item 2 da VM.
5. Mínimo estimado (a VM de teste usa 2 núcleos e 2 GB): 2 núcleos, 2 GB de RAM, 16 GB de disco. Com 2 GB o Chrome cabe, mas sites
   pesados sofrem. O agente desliga a GPU do Chrome sozinho (`--disable-gpu`) se ele cair
   2 vezes logo ao abrir; para forçar, `gpu = desligada` em `/etc/inovatech/agent.conf`.

## Boot em mini PCs / UEFI teimosa

**O problema:** em mini PCs como os da Elgin, o Calamares falhava no passo do GRUB
(`grub-install --target=x86_64-efi ... --bootloader-id=ubuntu`) porque a UEFI dessas placas
não aceita gravar a entrada de boot na NVRAM (`efibootmgr failed to register the boot entry`).
O Calamares então **abortava a instalação inteira** e o disco ficava sem boot.

**A solução:** gravar o GRUB no caminho de fallback da UEFI (`EFI/BOOT/BOOTX64.EFI`), que toda
placa procura sozinha, sem depender da NVRAM.

### Automático (já vem na ISO)

O técnico não precisa fazer nada: a instalação termina bootável mesmo que a NVRAM recuse.

1. **Passo `bootloader` do Calamares** (`/etc/calamares/modules/bootloader.conf`):
   `grubInstall: "/usr/local/sbin/inovatech-grub-install"` no lugar de `grub-install`. O
   wrapper roda o grub-install original; se ele falhar (NVRAM), repete com `--no-nvram`.
   Depois grava o fallback (`grub-install --removable`) e chama o `inovatech-efi-fallback`.
   Só devolve erro se nada bootável foi gravado: **o passo padrão não derruba mais a
   instalação**. Desligar o passo `bootloader` não seria seguro, porque ele também grava o
   debconf do GRUB e roda o `grub-mkconfig`. Por isso ele foi mantido e só o comando trocado.
2. **`installEFIFallback: false`** no mesmo arquivo: a cópia de fallback do próprio Calamares
   jogava o `grubx64.efi` por cima do shim em `EFI/BOOT/BOOTX64.EFI`, o que quebra o Secure
   Boot pelo fallback.
3. **Passo final novo**, `contextualprocess@inovatech_grub_fallback`
   (`/etc/calamares/modules/inovatech_grub_fallback.conf`, no `settings.conf` depois do
   `bootloader` e antes do `shellprocess@logs`, com o sistema ainda montado). Em UEFI, roda
   no sistema instalado:
   `grub-install --target=x86_64-efi --efi-directory=/boot/efi --removable --recheck`
   `&& grub-install ... --bootloader-id=ubuntu --no-nvram --recheck`
   `&& inovatech-efi-fallback /boot/efi && update-grub`. Em BIOS não faz nada.
4. **`inovatech-efi-fallback`** deixa `EFI/BOOT` = shim assinado (`BOOTX64.EFI`) + GRUB
   **normal** assinado (`grubx64.efi`) + `mmx64.efi` + o stub `grub.cfg`, **sem `fbx64.efi`**.
   Isso porque, como visto em VM:
   - o `--removable` da Ubuntu grava em `EFI/BOOT` a imagem de **CD** (`gcdx64.efi`), que
     procura `/.disk/info`. No disco instalado ela só acha o `grub.cfg` se a placa preencher o
     `$cmdpath`; no OVMF o boot parou no prompt `grub>`;
   - a instalação normal põe o `fbx64.efi` em `EFI/BOOT`, e com ele o shim tenta **gravar na
     NVRAM** antes de bootar, justamente o que a placa teimosa recusa.
5. **Atualizações do GRUB/shim depois de instalado.** O `postinst` deles
   (`grub-multi-install`) chama `grub-install` pelo PATH. Na placa teimosa, se esse
   grub-install falhar na NVRAM, o `grub-multi-install` faz `exit 1` e o pacote fica quebrado
   no dpkg. Por isso `/usr/local/sbin/grub-install` é um link para o `inovatech-grub-install`:
   o dpkg põe `/usr/local/sbin` primeiro no PATH, o wrapper repete sem NVRAM e mantém o
   `EFI/BOOT` certo. Ele chama o `/usr/sbin/grub-install` de verdade e repassa direto quem já
   pede `--removable`/`--no-nvram`, além do BIOS. Verificado num chroot do disco instalado:
   `grub-multi-install` → wrapper → `EFI/BOOT` normal, sem `fbx64.efi`.
6. **Gancho do apt** (`/etc/apt/apt.conf.d/99inovatech-efi-fallback`): depois de todo
   `apt`/`dpkg` roda o `inovatech-efi-fallback --apt`, como garantia extra para o `EFI/BOOT`.
   No live (sem `/boot/efi`) não faz nada.

O `bootloaderEntryName`/pasta `EFI/ubuntu` continuam os da Ubuntu (Secure Boot).

### Manual (plano B): ícone "Reparar boot (GRUB)" no pendrive

Para um PC instalado com uma ISO antiga (ou com a Lubuntu original) que ficou sem boot:

1. Boote o pendrive e entre na sessão ao vivo ("Instalar o Inova Tech OS neste PC" → *Try*).
2. Na área de trabalho, abra **"Reparar boot (GRUB)"**. Ele abre um terminal com
   `sudo inovatech-fix-grub`; o ícone só existe no live, não no quiosque instalado.
3. O script acha sozinho o sistema instalado (partição ext4 com `/etc/os-release` e
   `/usr/lib/grub/x86_64-efi`, em qualquer disco: `sda`, `nvme0n1`, `mmcblk0`), ignorando o
   pendrive (o disco de `/cdrom`/`/rofs`), e a partição EFI (FAT32) **no mesmo disco**. Com mais
   de um candidato, pede o número; sem nenhum, explica o que faltou e sai sem mexer em nada.
4. Mostra o resumo e pede **S** para gravar. Monta em `/mnt` (+ ESP em `/mnt/boot/efi` e os
   bind de `/dev`, `/dev/pts`, `/proc`, `/sys`, `/run`, um a um) e roda no chroot os mesmos
   passos do automático (`--removable`, `--no-nvram`, `inovatech-efi-fallback`, `update-grub`).
   Um `trap` desmonta tudo na saída, mesmo com erro. Pode rodar quantas vezes quiser.
5. No fim: **"Boot reparado, pode reiniciar e remover o pendrive"** ou a mensagem exata do erro.

Pela linha de comando: `sudo inovatech-fix-grub` (também fica instalado no sistema, em
`/usr/local/sbin`).

### Como foi testado (VM UEFI, OVMF, 2026-11-07)

- Instalação com a NVRAM recusando (kernel do pendrive com `inovatech.teste_nvram=falha`, que
  faz o wrapper tratar o grub-install normal como falho): o Calamares terminou ("All done") e
  a NVRAM ficou **sem** entrada "ubuntu". No primeiro boot só pelo disco, a VM subiu sozinha
  até a tela de pareamento do quiosque.
- Disco "quebrado" (só `EFI/ubuntu`, sem `EFI/BOOT`, NVRAM zerada): a VM caiu no PXE. O ícone
  do live achou `/dev/vda2` + `/dev/vda1`, ignorou o pendrive (`/dev/sr0`) e reparou. Rodado
  duas vezes seguidas, deu certo nas duas. Com a NVRAM zerada de novo, o disco bootou.
- Sem disco instalado, o ícone explica que não achou sistema e não altera nada.
- Ainda **não** testado num Elgin de verdade, nem com Secure Boot ligado.

## Depois de instalado

| O quê | Onde |
| --- | --- |
| Servidor do TV'sWEB | **F2 na tela de pareamento** (grava em `/etc/inovatech/servidor`, só sem pareamento). Padrão em `/etc/inovatech/agent.conf` (`servidor = http://192.168.10.5:8088/tv` = teste; produção: `http://192.168.10.5/tv`). Prioridade: `inovatech.servidor=` no GRUB > digitado > `agent.conf` |
| Trocar o servidor de um quiosque já pareado | despareie no painel (revogar) e use o F2, ou edite `/etc/inovatech/servidor` como administrador e reinicie o agente |
| Token | `/etc/inovatech/token` (dono quiosque, 0600). Esvaziar = parear de novo |
| Dados do PC | `inovatech-kiosk-agent --info` |
| Logs | `journalctl --user -u inovatech-kiosk-agent` (como quiosque) |
| Reiniciar o agente | `systemctl --user restart inovatech-kiosk-agent` (como quiosque) |
| Atualizar o agente | copie a pasta `kiosk-agent` nova e `sudo ./install.sh` (mantém conf e token) |
| Boot sumiu depois de mexer na BIOS/UEFI | pendrive → ícone "Reparar boot (GRUB)" (ver acima) |
| Voltar ao LXQt (manutenção) | `sudo systemctl disable inovatech-autologin` e ajuste `/etc/sddm.conf` |

## Limitações conhecidas

- O servidor padrão da ISO é o de **teste**: num quiosque de produção, troque pelo F2 antes de
  parear (ou gere a ISO com `agent.conf` apontando para a produção).

- A tela de boas-vindas do live ("Try / Install Lubuntu") e o papel de parede continuam os da
  Lubuntu. A primeira palavra do `.disk/info` também fica "Lubuntu" de propósito: o casper usa
  essa palavra como nome do usuário e do hostname do live.
- O GRUB do sistema instalado continua dizendo "Ubuntu" (de propósito, ver Secure Boot acima).
  Por padrão o Ubuntu nem mostra esse menu.
- O "Testar o quiosque sem instalar" usa o mesmo sistema da instalação, mas na RAM: serve para
  validar hardware e o pareamento, não para uso contínuo.
- `Ctrl+Alt+F1..F6` (terminais de texto) continuam ativos para o técnico. Neles só entra quem
  tem senha (o quiosque não tem).

## Segurança

Encontrou uma falha? Não abra issue pública: escreva para o autor pelo perfil do GitHub.
Nunca publique `.env`, a pasta de segredos nem dumps do banco.

## Licença

[GNU AGPL-3.0](LICENSE). Você pode usar, estudar, modificar e redistribuir; quem oferecer uma
versão modificada como serviço na rede precisa publicar o código dessa versão sob a mesma
licença.

Autor: John Lucky (Inova Tech). Projeto criado para a operação de uma rede de supermercados;
nomes de empresa, lojas, DVRs e endereços nesta versão pública são exemplos.
