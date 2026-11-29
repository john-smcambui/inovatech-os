#!/usr/bin/env bash
# =============================================================================
# Testa a ISO do Inova Tech OS numa VM (QEMU).
#
#   ./test-vm.sh             boota a ISO (menu: instalar / testar o quiosque)
#   ./test-vm.sh --instalar  boota a ISO com um disco virtual de 20 GB (out/vm-disco.qcow2)
#   ./test-vm.sh --disco     boota só o disco já instalado (o "primeiro boot")
#
# Variáveis: MEM (MB, padrão 2048: um PC fraco), CPUS (2), UEFI=1 (firmware UEFI
# em vez de BIOS), VNC=1 (força VNC mesmo com display).
#
# Tela: janela do QEMU se houver display; senão VNC em 127.0.0.1:5900 (de outro
# PC: ssh -L 5900:127.0.0.1:5900 servidor + um cliente VNC). Monitor do QEMU em
# out/vm-monitor.sock (screendump, sendkey). Rede: NAT do QEMU; a VM enxerga o
# servidor pelo IP da rede local, como um PC de verdade.
# Sem acesso ao /dev/kvm mas com Docker: roda este mesmo script num container com o KVM.
# =============================================================================
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ISO="$HERE/out/inovatech-os.iso"
DISCO="$HERE/out/vm-disco.qcow2"
MODO="${1:-iso}"

if ! { [ -r /dev/kvm ] && [ -w /dev/kvm ] && command -v qemu-system-x86_64 >/dev/null; }; then
    command -v docker >/dev/null || { echo "Sem acesso ao /dev/kvm (entre no grupo kvm) e sem Docker."; exit 1; }
    if ! docker image inspect inovatech-qemu:local >/dev/null 2>&1; then
        echo "Criando a imagem inovatech-qemu:local (QEMU + OVMF), só na primeira vez..."
        printf 'FROM ubuntu:24.04\nRUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends qemu-system-x86 qemu-utils ovmf && rm -rf /var/lib/apt/lists/*\n' \
            | docker build -q -t inovatech-qemu:local -
    fi
    echo "QEMU num container (KVM do host). VNC em 127.0.0.1:5900"
    # rede do host: o NAT do QEMU sai como o próprio servidor (pela rede do Docker o UFW barra a :8088)
    exec docker run --rm --name inovatech-vm --device /dev/kvm --network host -v "$HERE":/build \
        -e MEM="${MEM:-}" -e CPUS="${CPUS:-}" -e UEFI="${UEFI:-}" -e VNC=1 -e DONO="$(id -u):$(id -g)" \
        inovatech-qemu:local bash /build/test-vm.sh "$MODO"
fi

[ "$MODO" = --disco ] || [ -f "$ISO" ] || { echo "ISO não encontrada: $ISO (rode ./build-iso.sh)"; exit 1; }
args=(-enable-kvm -cpu host -m "${MEM:-2048}" -smp "${CPUS:-2}" -vga std -usb -device usb-tablet
      -netdev user,id=n0 -device virtio-net-pci,netdev=n0
      -monitor "unix:$HERE/out/vm-monitor.sock,server,nowait" -name "Inova Tech OS")
case "$MODO" in
    iso)        args+=(-cdrom "$ISO" -boot d) ;;
    --instalar) args+=(-cdrom "$ISO" -boot d -drive "file=$DISCO,if=virtio,format=qcow2") ;;
    --disco)    args+=(-boot c -drive "file=$DISCO,if=virtio,format=qcow2") ;;
    *) echo "uso: $0 [--instalar|--disco]"; exit 1 ;;
esac
if [ "$MODO" != iso ] && [ ! -f "$DISCO" ]; then
    qemu-img create -f qcow2 "$DISCO" 20G
fi
if [ -n "${UEFI:-}" ]; then
    [ -f "$HERE/out/vm-uefi-vars.fd" ] || cp /usr/share/OVMF/OVMF_VARS_4M.fd "$HERE/out/vm-uefi-vars.fd"
    args+=(-drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd
           -drive "if=pflash,format=raw,file=$HERE/out/vm-uefi-vars.fd")
fi
if [ -n "${VNC:-}" ] || [ -z "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]; then
    args+=(-display none -vnc 127.0.0.1:0)
fi
# arquivos criados no container voltam para o usuário do host
[ -z "${DONO:-}" ] || trap 'chown "$DONO" "$HERE"/out/vm-* 2>/dev/null || true' EXIT
rm -f "$HERE/out/vm-monitor.sock"
[ -z "${DONO:-}" ] || umask 000   # socket do monitor acessível ao usuário do host
qemu-system-x86_64 "${args[@]}"
