#!/usr/bin/env bash
# =============================================================================
# Inova Tech OS: remaster reproduzível da Lubuntu 24.04 (iso-base/) com o agente
# do quiosque do TV'sWEB.  Saída: out/inovatech-os.iso (+ .sha256)
#
#   ./build-iso.sh              como usuário comum: roda tudo dentro de um container
#                               Docker (ubuntu:24.04, --privileged para o chroot)
#   sudo ./build-iso.sh         direto no host (Ubuntu/Debian com squashfs-tools e xorriso)
#
# Variáveis: BASE_ISO (padrão: a 1ª .iso de iso-base/), AGENT_DIR (padrão:
# ../tvsweb-staging/kiosk-agent), MOSAICO_DIR (padrão: ../tvsweb-staging/kiosk-mosaic),
# KEEP_WORK=1 (não apaga work/ no fim).
#
# Etapas: extrai o squashfs -> chroot: kiosk-agent/install.sh --pacotes (Openbox,
# unclutter, Google Chrome, usuário quiosque, sessão, autologin) + marca -> valida
# no chroot -> mksquashfs -> xorriso reaproveitando o boot BIOS+UEFI da ISO
# original (-boot_image any replay) -> valida a ISO.
# =============================================================================
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
VERSAO="$(cat "$HERE/VERSION")"
BASE_ISO="${BASE_ISO:-$(ls "$HERE"/iso-base/*.iso 2>/dev/null | head -1)}"
AGENT_DIR="${AGENT_DIR:-$HERE/../tvsweb-staging/kiosk-agent}"
MOSAICO_DIR="${MOSAICO_DIR:-$HERE/../tvsweb-staging/kiosk-mosaic}"
WORK="${WORK:-$HERE/work}"
OUT="${OUT:-$HERE/out/inovatech-os.iso}"
ROOTFS="$WORK/rootfs"

etapa() { printf '\n=== %s ===\n' "$*"; }
falha() { echo "❌ $*" >&2; exit 1; }

[ -f "$BASE_ISO" ] || falha "ISO base não encontrada (coloque a Lubuntu 24.04 em $HERE/iso-base/)"
[ -x "$AGENT_DIR/install.sh" ] || falha "kiosk-agent não encontrado em $AGENT_DIR"
[ -x "$MOSAICO_DIR/install.sh" ] || falha "kiosk-mosaic não encontrado em $MOSAICO_DIR"

# --- sem root: refaz tudo dentro de um container (não precisa de sudo nem de xorriso no host)
if [ "$(id -u)" != 0 ]; then
    command -v docker >/dev/null || falha "rode com sudo ou instale o Docker"
    AGENT_ABS="$(cd "$AGENT_DIR" && pwd)"
    MOSAICO_ABS="$(cd "$MOSAICO_DIR" && pwd)"
    echo "Sem root: build dentro do container ubuntu:24.04 (--privileged, para montar /proc e /dev no chroot)."
    exec docker run --rm --privileged \
        -v "$HERE":/build -v "$AGENT_ABS":/agent:ro -v "$MOSAICO_ABS":/mosaico:ro \
        -e BASE_ISO="/build/iso-base/$(basename "$BASE_ISO")" -e AGENT_DIR=/agent -e MOSAICO_DIR=/mosaico \
        -e WORK=/build/work -e OUT=/build/out/inovatech-os.iso \
        -e KEEP_WORK="${KEEP_WORK:-}" -e DONO="$(id -u):$(id -g)" \
        ubuntu:24.04 bash /build/build-iso.sh
fi

desmontar() {
    for m in dev/pts dev proc sys run; do
        mountpoint -q "$ROOTFS/$m" 2>/dev/null && umount -l "$ROOTFS/$m" || true
    done
}
finalizar() {
    local rc=$?
    desmontar
    if [ -z "${KEEP_WORK:-}" ] && [ -d "$WORK" ]; then rm -rf "$WORK"; fi
    # no container os arquivos nascem como root: devolve a saída ao usuário do host
    if [ -n "${DONO:-}" ]; then chown -R "$DONO" "$(dirname "$OUT")" 2>/dev/null || true; [ -d "$WORK" ] && chown -R "$DONO" "$WORK"; fi
    [ $rc = 0 ] || echo "❌ build falhou (código $rc)" >&2
}
trap finalizar EXIT

etapa "[1/8] Ferramentas e espaço"
if ! command -v xorriso >/dev/null || ! command -v mksquashfs >/dev/null; then
    apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq squashfs-tools xorriso >/dev/null
fi
mkdir -p "$WORK" "$(dirname "$OUT")"
livre_gb=$(( $(df -Pk "$WORK" | awk 'NR==2 {print $4}') / 1024 / 1024 ))
[ "$livre_gb" -ge 20 ] || falha "pouco espaço em $WORK: ${livre_gb} GB (precisa de ~20 GB)"
echo "ISO base: $BASE_ISO"; echo "Agente:   $AGENT_DIR"; echo "Mosaico:  $MOSAICO_DIR"; echo "Livre:    ${livre_gb} GB"

etapa "[2/8] Extraindo o sistema da ISO base"
rm -rf "$ROOTFS" "$WORK/iso"
mkdir -p "$WORK/iso/casper" "$WORK/iso/boot/grub" "$WORK/iso/.disk"
xorriso -osirrox on -indev "$BASE_ISO" \
    -extract /casper/filesystem.squashfs "$WORK/base.squashfs" \
    -extract /boot/grub/loopback.cfg "$WORK/iso/boot/grub/loopback.cfg" \
    -extract /md5sum.txt "$WORK/md5sum.txt" \
    -extract /.disk/info "$WORK/iso/.disk/info" 2>&1 | grep -v '^xorriso : UPDATE' || true
[ -s "$WORK/base.squashfs" ] || falha "não consegui extrair /casper/filesystem.squashfs de $BASE_ISO"
COMP=$(unsquashfs -s "$WORK/base.squashfs" | awk '/^Compression/ {print $2}')
BLOCO=$(unsquashfs -s "$WORK/base.squashfs" | awk '/^Block size/ {print $3}')
echo "squashfs original: compressão $COMP, bloco $BLOCO"
unsquashfs -q -no-progress -d "$ROOTFS" "$WORK/base.squashfs"
rm -f "$WORK/base.squashfs"
LISTAS_ORIGINAIS=$(find "$ROOTFS/var/lib/apt/lists" -maxdepth 1 -type f -name '*_Packages*' | grep -c . || true)

etapa "[3/8] Preparando o chroot"
mount --bind /dev "$ROOTFS/dev"; mount -t devpts devpts "$ROOTFS/dev/pts"
mount -t proc proc "$ROOTFS/proc"; mount -t sysfs sysfs "$ROOTFS/sys"; mount -t tmpfs tmpfs "$ROOTFS/run"
mv "$ROOTFS/etc/resolv.conf" "$ROOTFS/etc/resolv.conf.inovatech"     # symlink do systemd-resolved
cat /etc/resolv.conf > "$ROOTFS/etc/resolv.conf"
printf '#!/bin/sh\nexit 101\n' > "$ROOTFS/usr/sbin/policy-rc.d"; chmod +x "$ROOTFS/usr/sbin/policy-rc.d"   # nada de subir serviço no chroot
cp -a "$AGENT_DIR" "$ROOTFS/tmp/kiosk-agent"
rm -rf "$ROOTFS/tmp/kiosk-agent/tests" "$ROOTFS/tmp/kiosk-agent/__pycache__"
cp -a "$MOSAICO_DIR" "$ROOTFS/tmp/kiosk-mosaic"
rm -rf "$ROOTFS/tmp/kiosk-mosaic/tests" "$ROOTFS/tmp/kiosk-mosaic/__pycache__"

etapa "[4/8] Instalando o agente do quiosque e as dependências (chroot)"
chroot "$ROOTFS" env SEM_USUARIO=1 /tmp/kiosk-agent/install.sh --pacotes   # usuário: criado no boot
# mosaico de câmeras ao vivo (Aplicação nativa do TV'sWEB): mpv + drivers VAAPI
chroot "$ROOTFS" /tmp/kiosk-mosaic/install.sh --pacotes

etapa "[5/8] Marca Inova Tech OS"
BASE_NOME=$(sed -n 's/^PRETTY_NAME="\(.*\)"/\1/p' "$ROOTFS/usr/lib/os-release")
sed -i "s/^PRETTY_NAME=.*/PRETTY_NAME=\"Inova Tech OS $VERSAO ($BASE_NOME)\"/" "$ROOTFS/usr/lib/os-release"
grep -q '^VARIANT_ID=' "$ROOTFS/usr/lib/os-release" || printf 'VARIANT="Inova Tech OS"\nVARIANT_ID=inovatech\n' >> "$ROOTFS/usr/lib/os-release"
sed -i "s/^DISTRIB_DESCRIPTION=.*/DISTRIB_DESCRIPTION=\"Inova Tech OS $VERSAO ($BASE_NOME)\"/" "$ROOTFS/etc/lsb-release"
printf 'Inova Tech OS %s \\n \\l\n\n' "$VERSAO" > "$ROOTFS/etc/issue"
echo "$VERSAO" > "$ROOTFS/etc/inovatech/VERSION"
# instalador (Calamares): só os nomes exibidos; bootloaderEntryName fica (é o diretório EFI do Secure Boot)
for b in "$ROOTFS"/etc/calamares/branding/*/branding.desc "$ROOTFS"/usr/share/calamares/branding/*/branding.desc; do
    [ -f "$b" ] || continue
    sed -i -E "s/^( *(productName|shortProductName|versionedName|shortVersionedName): *).*/\1\"Inova Tech OS\"/" "$b"
    echo "marca no instalador: $b"
done
# --- boot em UEFI teimosa (mini PCs Elgin e afins): ver "Boot em mini PCs / UEFI teimosa" no README
LIVE="$HERE/live"
install -D -m 0755 "$LIVE/inovatech-fix-grub"      "$ROOTFS/usr/local/sbin/inovatech-fix-grub"
install -D -m 0755 "$LIVE/inovatech-grub-install"  "$ROOTFS/usr/local/sbin/inovatech-grub-install"
install -D -m 0755 "$LIVE/inovatech-efi-fallback"  "$ROOTFS/usr/local/sbin/inovatech-efi-fallback"
# atualizações do GRUB/shim (grub-multi-install no postinst) chamam "grub-install" pelo PATH, e o
# dpkg põe /usr/local/sbin primeiro: assim elas também passam pelo wrapper (não quebram o dpkg
# numa placa que recusa a NVRAM e mantêm o EFI/BOOT certo)
ln -sfn inovatech-grub-install "$ROOTFS/usr/local/sbin/grub-install"
install -D -m 0644 "$LIVE/99inovatech-efi-fallback" "$ROOTFS/etc/apt/apt.conf.d/99inovatech-efi-fallback"
install -D -m 0755 "$LIVE/reparar-boot-terminal"   "$ROOTFS/usr/lib/inovatech/reparar-boot-terminal"
install -D -m 0755 "$LIVE/inovatech-live-atalhos"  "$ROOTFS/usr/lib/inovatech/inovatech-live-atalhos"
install -D -m 0644 "$LIVE/reparar-boot.desktop"    "$ROOTFS/usr/share/inovatech/reparar-boot.desktop"
install -D -m 0644 "$LIVE/inovatech-live-atalhos.desktop" "$ROOTFS/etc/xdg/autostart/inovatech-live-atalhos.desktop"
install -D -m 0644 "$LIVE/inovatech-reparar-boot.svg" "$ROOTFS/usr/share/icons/hicolor/scalable/apps/inovatech-reparar-boot.svg"
[ -f "$ROOTFS/usr/share/icons/hicolor/icon-theme.cache" ] && chroot "$ROOTFS" gtk-update-icon-cache -qf /usr/share/icons/hicolor 2>/dev/null || true
# Calamares: (1) o passo bootloader chama o nosso grub-install (não derruba a instalação
# quando a NVRAM recusa a entrada e sempre deixa EFI/BOOT bootável sem NVRAM); (2) a cópia
# de fallback do próprio Calamares desligada (ela copiaria o grubx64.efi por cima do shim em
# EFI/BOOT/BOOTX64.EFI e quebraria o Secure Boot pelo fallback); (3) passo final
# contextualprocess@inovatech_grub_fallback antes do shellprocess@logs. Depois de instalado,
# o gancho do apt (99inovatech-efi-fallback) mantém o EFI/BOOT certo nas atualizações do GRUB.
CAL="$ROOTFS/etc/calamares"
install -D -m 0644 "$LIVE/calamares/inovatech_grub_fallback.conf" "$CAL/modules/inovatech_grub_fallback.conf"
sed -i -E 's|^grubInstall:.*|grubInstall: "/usr/local/sbin/inovatech-grub-install"|' "$CAL/modules/bootloader.conf"
grep -q '^installEFIFallback:' "$CAL/modules/bootloader.conf" \
    && sed -i -E 's|^installEFIFallback:.*|installEFIFallback: false|' "$CAL/modules/bootloader.conf" \
    || echo 'installEFIFallback: false' >> "$CAL/modules/bootloader.conf"
if ! grep -q 'inovatech_grub_fallback' "$CAL/settings.conf"; then
    sed -i -e '/^instances:/a - id: inovatech_grub_fallback\n  module: contextualprocess\n  config: inovatech_grub_fallback.conf' \
           -e 's|^\(\s*\)- shellprocess@logs$|\1- contextualprocess@inovatech_grub_fallback\n&|' "$CAL/settings.conf"
fi
echo "boot UEFI teimosa: inovatech-fix-grub, ícone do live e passos no Calamares"

# a 1ª palavra do .disk/info vira o usuário e o hostname do live (casper): fica a original ("Lubuntu")
printf '%s - Inova Tech OS %s (%s)\n' "$(cat "$WORK/iso/.disk/info")" "$VERSAO" "$(date -u +%Y-%m-%d)" > "$WORK/iso/.disk/info"

etapa "[6/8] Validando o sistema (chroot)"
erros=0
# sem pipefail aqui: "lista | grep -q" encerra o pipe cedo e o SIGPIPE viraria falso negativo
checa() { if (set +o pipefail; eval "$2") >/dev/null 2>&1; then printf '   ok      %s\n' "$1"; else printf '   FALHOU  %s\n' "$1"; erros=$((erros+1)); fi; }
emchroot() { chroot "$ROOTFS" "$@"; }
for p in openbox unclutter x11-xserver-utils python3 google-chrome-stable sddm mpv intel-media-va-driver i965-va-driver mesa-va-drivers vainfo; do
    checa "pacote $p" "emchroot dpkg-query -W -f='\${Status}' $p | grep -q 'install ok installed'"
done
checa "google-chrome-stable no PATH"        "emchroot sh -c 'command -v google-chrome-stable'"
checa "SDDM é o gerenciador de login"       "readlink $ROOTFS/etc/systemd/system/display-manager.service | grep -q sddm"
checa "/etc/inovatech é do root (0755)"     "[ \"\$(stat -c '%U %a' $ROOTFS/etc/inovatech)\" = 'root 755' ]"
checa "agent.conf"                          "grep -q '^servidor' $ROOTFS/etc/inovatech/agent.conf"
checa "agente compila"                      "emchroot python3 -m py_compile /opt/inovatech/kiosk-agent/inovatech_agent.py"
checa "agente --info acha o Chrome"         "emchroot python3 /opt/inovatech/kiosk-agent/inovatech_agent.py --info | grep -q google-chrome"
checa "nenhum usuário UID 1000-59999 (live)" "! awk -F: '\$3>=1000 && \$3<60000' $ROOTFS/etc/passwd | grep -q ."
checa "criação do quiosque no boot"         "[ -x $ROOTFS/usr/lib/inovatech/criar-usuario ] && grep -q criar-usuario $ROOTFS/usr/lib/inovatech/autologin"
checa "sessão do quiosque (xsession)"       "grep -q kiosk-session $ROOTFS/usr/share/xsessions/inovatech-kiosk.desktop"
checa "openbox-rc.xml é XML válido"         "python3 -c 'import sys,xml.dom.minidom; xml.dom.minidom.parse(sys.argv[1])' $ROOTFS/etc/inovatech/openbox-rc.xml || emchroot python3 -c 'import xml.dom.minidom; xml.dom.minidom.parse(\"/etc/inovatech/openbox-rc.xml\")'"
checa "mosaico: inovatech-mosaico --versao" "emchroot inovatech-mosaico --versao | grep -qE '^[0-9]+\.[0-9]+'"
checa "mosaico: mpv aceita as opções usadas" "emchroot mpv --profile=low-latency --rtsp-transport=tcp --hwdec=auto --no-osc --no-input-default-bindings --loop-file=no --no-audio --no-border --keepaspect-window=no --input-terminal=no --term-osd=no --vo=null --frames=1 --really-quiet av://lavfi:testsrc"
checa "openbox: regra do mosaico (mpv sem tela cheia)" "grep -q 'application class=\"mpv\"' $ROOTFS/etc/inovatech/openbox-rc.xml"
checa "serviço do usuário do agente"        "[ -f $ROOTFS/usr/lib/systemd/user/inovatech-kiosk-agent.service ]"
checa "autologin habilitado no boot"        "[ -L $ROOTFS/etc/systemd/system/graphical.target.wants/inovatech-autologin.service ]"
checa "scripts da sessão (sh -n)"           "for s in kiosk-session kiosk-startup autologin; do sh -n $ROOTFS/usr/lib/inovatech/\$s || exit 1; done"
checa "autologin reconhece o live (/rofs)"   "grep -q '/rofs/etc' $ROOTFS/usr/lib/inovatech/autologin"
checa "perfil AppArmor do Chrome existe"    "[ -f $ROOTFS/etc/apparmor.d/chrome ]"
checa "política do Chrome"                  "[ -f $ROOTFS/etc/opt/chrome/policies/managed/inovatech.json ]"
checa "apt update funciona (repo do Google)" "emchroot apt-get update -qq"
checa "nada de sudo novo no sudoers"        "! grep -rqs quiosque $ROOTFS/etc/sudoers $ROOTFS/etc/sudoers.d"
checa "inovatech-fix-grub (bash -n)"        "[ -x $ROOTFS/usr/local/sbin/inovatech-fix-grub ] && bash -n $ROOTFS/usr/local/sbin/inovatech-fix-grub"
checa "scripts do boot UEFI (sh -n)"        "for s in usr/local/sbin/inovatech-grub-install usr/local/sbin/inovatech-efi-fallback usr/lib/inovatech/reparar-boot-terminal usr/lib/inovatech/inovatech-live-atalhos; do [ -x $ROOTFS/\$s ] && sh -n $ROOTFS/\$s || exit 1; done"
checa "grub-install do PATH é o wrapper"    "[ \"\$(readlink $ROOTFS/usr/local/sbin/grub-install)\" = inovatech-grub-install ] && grep -q '^REAL=/usr/sbin/grub-install' $ROOTFS/usr/local/sbin/inovatech-grub-install"
checa "gancho do apt (EFI/BOOT nas atualizações)" "grep -q inovatech-efi-fallback $ROOTFS/etc/apt/apt.conf.d/99inovatech-efi-fallback && emchroot apt-config dump | grep -q inovatech-efi-fallback"
checa "atalho Reparar boot + autostart"     "grep -q inovatech-reparar-boot $ROOTFS/usr/share/inovatech/reparar-boot.desktop && grep -q live-atalhos $ROOTFS/etc/xdg/autostart/inovatech-live-atalhos.desktop"
checa "Calamares: grubInstall é o nosso"    "grep -qx 'grubInstall: \"/usr/local/sbin/inovatech-grub-install\"' $ROOTFS/etc/calamares/modules/bootloader.conf"
checa "Calamares: fallback próprio desligado" "grep -qx 'installEFIFallback: false' $ROOTFS/etc/calamares/modules/bootloader.conf"
checa "Calamares: passo final declarado"    "grep -A2 'id: inovatech_grub_fallback' $ROOTFS/etc/calamares/settings.conf | grep -q 'config: inovatech_grub_fallback.conf'"
checa "Calamares: passo final depois do bootloader e antes do logs" "awk '/^- exec:/{e=1} e&&/- bootloader\$/{b=NR} e&&/inovatech_grub_fallback\$/{f=NR} e&&/shellprocess@logs\$/{l=NR} END{exit !(b&&f&&l&&b<f&&f<l)}' $ROOTFS/etc/calamares/settings.conf"
[ "$erros" = 0 ] || falha "$erros verificação(ões) falharam no chroot"

# limpeza: o machine-id PRECISA ir vazio (cada PC gera o seu; o device_id do agente vem dele)
emchroot apt-get clean
[ "$LISTAS_ORIGINAIS" != 0 ] || find "$ROOTFS/var/lib/apt/lists" -maxdepth 1 -type f ! -name lock -delete
rm -rf "$ROOTFS/tmp/kiosk-agent" "$ROOTFS/tmp/kiosk-mosaic" "$ROOTFS/usr/sbin/policy-rc.d" "$ROOTFS/root/.cache"
rm -f "$ROOTFS/etc/resolv.conf"; mv "$ROOTFS/etc/resolv.conf.inovatech" "$ROOTFS/etc/resolv.conf"
: > "$ROOTFS/etc/machine-id"
emchroot dpkg-query -W --showformat='${binary:Package}\t${Version}\n' > "$WORK/iso/casper/filesystem.manifest"   # mesmo formato do original
desmontar
du -sx --block-size=1 "$ROOTFS" | cut -f1 > "$WORK/iso/casper/filesystem.size"

etapa "[7/8] Comprimindo o sistema (mksquashfs $COMP; demora)"
mksquashfs "$ROOTFS" "$WORK/iso/casper/filesystem.squashfs" -noappend -comp "$COMP" -b "$BLOCO" -processors "$(nproc)" -no-progress
rm -rf "$ROOTFS"

# GRUB da ISO: instalar (padrão) ou testar o quiosque sem instalar. Sem acento: o GRUB em
# modo texto (BIOS) não tem a fonte e mostra "?"
cat > "$WORK/iso/boot/grub/grub.cfg" <<'EOF'
set timeout=10

loadfont unicode

set menu_color_normal=white/black
set menu_color_highlight=black/light-gray

menuentry "Instalar o Inova Tech OS neste PC" {
	set gfxpayload=keep
	linux	/casper/vmlinuz  --- quiet splash
	initrd	/casper/initrd
}
menuentry "Testar o quiosque sem instalar" {
	set gfxpayload=keep
	linux	/casper/vmlinuz inovatech.kiosk=1 --- quiet splash
	initrd	/casper/initrd
}
menuentry "Instalar (modo seguro, nomodeset)" {
	set gfxpayload=keep
	linux	/casper/vmlinuz nomodeset  --- quiet splash
	initrd	/casper/initrd
}
menuentry "Testar o quiosque (modo seguro, nomodeset)" {
	set gfxpayload=keep
	linux	/casper/vmlinuz nomodeset inovatech.kiosk=1 --- quiet splash
	initrd	/casper/initrd
}
grub_platform
if [ "$grub_platform" = "efi" ]; then
menuentry 'Boot from next volume' {
	exit 1
}
menuentry 'UEFI Firmware Settings' {
	fwsetup
}
else
menuentry 'Test memory' {
	linux16 /boot/memtest86+x64.bin
}
fi
EOF
sed -i -e 's/"Try or Install Lubuntu"/"Instalar o Inova Tech OS neste PC"/' -e 's/"Lubuntu (safe graphics)"/"Instalar (modo seguro, nomodeset)"/' \
    "$WORK/iso/boot/grub/loopback.cfg"

# md5sum.txt (o casper confere no boot): troca as linhas dos arquivos alterados
cd "$WORK/iso"
md5_novo() { printf '%s  ./%s\n' "$(md5sum "$1" | cut -d' ' -f1)" "$1"; }
ALTERADOS="casper/filesystem.squashfs casper/filesystem.manifest casper/filesystem.size boot/grub/grub.cfg boot/grub/loopback.cfg .disk/info"
{
    grep -v -E "  \./(casper/filesystem\.(squashfs|squashfs\.gpg|manifest|size)|boot/grub/(grub|loopback)\.cfg|\.disk/info)$" "$WORK/md5sum.txt"
    for f in $ALTERADOS; do md5_novo "$f"; done
} > md5sum.txt
cd - >/dev/null

etapa "[8/8] Gerando a ISO (boot BIOS+UEFI da ISO original)"
rm -f "$OUT" "$OUT.sha256"
MAPAS=()
for f in $ALTERADOS md5sum.txt; do MAPAS+=(-map "$WORK/iso/$f" "/$f"); done
xorriso -indev "$BASE_ISO" -outdev "$OUT" -volid "INOVATECH_OS" \
    "${MAPAS[@]}" -rm /casper/filesystem.squashfs.gpg -- \
    -boot_image any replay 2>&1 | grep -vE '^xorriso : UPDATE|^\s*$' | tail -15

echo; echo "Validando a ISO:"
erros=0
REL=$(xorriso -indev "$OUT" -report_el_torito plain 2>/dev/null)
checa "boot BIOS (El Torito)"               "grep -q 'BIOS  y' <<< \"\$REL\""
checa "boot UEFI (El Torito)"               "grep -q 'UEFI  y' <<< \"\$REL\""
checa "squashfs novo na ISO"                "xorriso -indev $OUT -lsl /casper/filesystem.squashfs 2>/dev/null | grep -q filesystem.squashfs"
checa "assinatura antiga removida"          "! xorriso -indev $OUT -lsl /casper 2>/dev/null | grep -q squashfs.gpg"
checa "menu do GRUB com Inova Tech OS"      "xorriso -osirrox on -indev $OUT -extract /boot/grub/grub.cfg $WORK/g.cfg >/dev/null 2>&1 && grep -q 'Testar o quiosque' $WORK/g.cfg"
checa "agente dentro do squashfs"           "unsquashfs -l $WORK/iso/casper/filesystem.squashfs | grep -q opt/inovatech/kiosk-agent/inovatech_agent.py"
LISTA_SQ=$(unsquashfs -l "$WORK/iso/casper/filesystem.squashfs")
checa "inovatech-fix-grub no squashfs"      "grep -q 'usr/local/sbin/inovatech-fix-grub\$' <<< \"\$LISTA_SQ\""
checa "atalho Reparar boot no squashfs"     "grep -q 'usr/share/inovatech/reparar-boot.desktop\$' <<< \"\$LISTA_SQ\" && grep -q 'etc/xdg/autostart/inovatech-live-atalhos.desktop\$' <<< \"\$LISTA_SQ\""
checa "settings.conf com o passo final"     "unsquashfs -cat $WORK/iso/casper/filesystem.squashfs etc/calamares/settings.conf | grep -q 'contextualprocess@inovatech_grub_fallback'"
checa "machine-id vazio no squashfs"        "unsquashfs -cat $WORK/iso/casper/filesystem.squashfs etc/machine-id | wc -c | grep -qx 0"
[ "$erros" = 0 ] || falha "$erros verificação(ões) falharam na ISO"
(cd "$(dirname "$OUT")" && sha256sum "$(basename "$OUT")" > "$(basename "$OUT").sha256")
echo; echo "✅ $(du -h "$OUT" | cut -f1)  $OUT"; cat "$OUT.sha256"
