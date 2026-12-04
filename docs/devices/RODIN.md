# rodin — POCO X7 Pro (MediaTek MT6899 / Dimensity 8400-Ultra)

Status: **perfil medido e deploy framework-only executado (03/12/2026). O rootfs
Debian e a sessão VNC foram testados e removidos em 04/12/2026 por decisão do
dono: o objetivo é Linux nativo, que exige kernel/ROM — ver
[RODIN-LINUX-NATIVO.md](RODIN-LINUX-NATIVO.md).**
Todas as linhas abaixo foram obtidas com o kernel vivo em 03–04/12/2026, não com
documentação de terceiro. Onde não houve teste, está escrito "não testado".

- Android 17 / ColorOS 17 portada sobre vendor Xiaomi (`CPH2873_17.0.0.110(EX01)`)
- Kernel `6.6.144-EVONIX-COS-O+-V4.6.1`, aarch64, PREEMPT
- Root: KernelSU embutido no kernel; SELinux **Enforcing**
- 12 GB RAM · 480 GB de armazenamento, 361 GB livres

## 1. Primitivos presentes

| Primitivo | Como foi verificado | Resultado |
|---|---|---|
| mount / pid / net / uts / ipc namespaces | `unshare -m`, `-p -f`, `-n`, `-U -m` | funciona |
| **user namespace** | `unshare -U`, `-Ur` | **EPERM** (política, com `CONFIG_USER_NS=y` e `max_user_namespaces=42379`) |
| binder | `binderfs` montado; `/dev/binder`, `hwbinder`, `vndbinder` | funciona |
| GPU | `/dev/mali0`; módulo `mali_kbase_mt6899_r49` (2,4 MB, 117 usuários) | presente, **blob** |
| DRM | `/dev/dri/card0` (`mediatek-drm`, `root:alarm 660`); conectores `DSI-1`, `DP-1` | presente, master é do SurfaceFlinger |
| DMA-BUF | `/dev/dma_heap/{mtk_mm,mtk_mm-uncached,mtk_prot_region}` + `/dev/udmabuf` | presente |
| Toque | evdev `/dev/input/event3` = `goodix_ts`; `uinput-xiaomi`; `rodin-gesture-bridge` | presente |
| Áudio | `/dev/snd/controlC0` e PCMs; HAL `audio.primary.mt6899.so` | presente |
| Wi-Fi cliente | `iw dev wlan0 scan` | 25 APs |
| Wi-Fi monitor | `iw dev wlan0 interface add ... type monitor` | **recusado (-95)** |
| Wi-Fi AP (vif) | `... type __ap` | criado e removido |
| USB OTG host | `role=host`, `xhci`, `cdc_ether`, `ftdi_sio` | funciona |
| USB gadget | `configfs` | **não montado**; `dummy_udc` ausente |
| Câmera | 188 nós `/dev/video*` | presentes, sem libcamera |
| eBPF | syscall + JIT + BTF | funciona |

## 2. O que isso significa para o LSA

- **Não há driver de GPU upstream.** `panthor` não existe neste kernel; a Mali-G720
  só é acessível pelo blob. O caminho gráfico é o genérico do LSA
  (Mesa/VirGL/virpipe → GPUBridge → pilha Android).
- **Sem KMS livre.** `card0` existe, mas quem detém o DRM master é o SurfaceFlinger.
  Um compositor gráfico não pode assumir o device com o Android rodando.
- **Sem user namespace.** Flatpak/bubblewrap/Docker rootless ficam de fora;
  o modelo é chroot com root, que é o que o LSA já faz.
- **Toque e áudio são acessíveis** por evdev e ALSA direto — não dependem de bridge.
- **Monitor mode não existe**: playbooks de captura Wi-Fi continuam limitados a survey.

## 3. Comparação dos caminhos de desktop

| Caminho | O que exige | Status no rodin |
|---|---|---|
| X11 via LSA-X11 (Termux:X11) | Termux + root + socket X11 no chroot | viável; é o caminho validado do LSA em outro aparelho |
| KDE Plasma / Omarchy (Hyprland) | compositor Wayland com EGL/GBM | exige backend headless + VirGL; **não testado** |
| Ubuntu Touch / Lomiri | Halium, libhybris, kernel próprio | fora de escopo: dependeteria kernel e partição próprios |
| Android como hospedeiro + apps Linux | LSA providers | é a proposta do LSA e a única que preserva modem/câmera/energia |

Decisão sugerida: **X11 primeiro** (menor risco, prova valor em dias) e Wayland com
backend headless depois, medindo custo de GPU. Omarchy entra como meta de experiência
— Arch + Hyprland — não como pré-requisito de arquitetura.

## 4. Estado do ambiente no aparelho

- `com.termux` instalado com bootstrap funcional (193 MB, UID/GID `10369:10369`,
  grupos `1015 1023 1028 3003`). O home **não está vazio** (`.ssh`, `.zshrc`,
  `.termux`, `.bash_history`); nada dele foi apagado no deploy.
- Root: KernelSU embutido no kernel (`/data/adb/ksud`, `/system/bin/su`), sem app
  manager instalado. O `su` expõe `--supp-group`, que o deployer exige.
- O host OpenBot roda em chroot Arch com `/data` montado em `/mnt/data-android`;
  comandos que precisam dos caminhos reais (`/data/local`, `/data/data/com.termux`)
  são executados no mount namespace do PID 1: `nsenter -t 1 -m -- /system/bin/sh`.
- Chroot Arch Linux ARM já operante (é onde o host OpenBot roda); o LSA assume
  Termux como camada de execução, então os dois caminhos precisam ser reconciliados.
- O host OpenBot roda no mesmo aparelho: qualquer teste que derrube tela, toque ou
  rede derruba também a sessão do agente.

## 5. Deploy framework-only (03/12/2026)

Status: **executado; framework instalado; rootfs Debian ausente por escolha.**

### 5.1 Pacote sem PowerShell

O builder oficial é `tools/build_deploy_package.ps1` (Windows/Cygwin), inexistente
aqui. O pacote foi montado à mão com o mesmo layout de `LSADeploy`:

- `deploy.sh`, `VERSION`, `README.txt`, `RELEASE_NOTES.md`
- `payload/RootStart.tar` e `payload/NonRootStart.tar` **reconstruídos do `source/`**
  para este teste: os tars versionados em `c4c048b` não continham `rodin.provider`.
  O builder oficial regenera os dois (`build_package.ps1` roda antes de
  `build_deploy_package.ps1`), então o `source/` é a referência; os binários
  versionados não foram alterados neste commit.
- `apps/{termux-api,lsa-x11}.apk` + `manifest/APPS.tsv`
- `bootstrap/architecture-normalize.sh`, `bootstrap/rootstart_pty.py`
- `bootstrap/mountns/lsa-mountns-arm64` compilado de
  `source/RootStart/Tools/mountns/lsa_mountns.c` com
  `aarch64-linux-gnu-gcc -static -O2` (sha256 `cced9b204ecc…`); validado com
  `/system/bin/true` antes do deploy
- `manifest/PAYLOAD-SHA256SUMS` regerado

Comando usado (root, namespace do init):

```sh
nsenter -t 1 -m -- /system/bin/sh -c \
  'cd /data/local/lsa-verify-20261203 && sh ./deploy.sh framework-only'
```

### 5.2 O que rodou

- Validação de checksum do release: **passou**.
- Preflight: Android 17 / API 37, `arm64-v8a` → arm64, Termux `10369:10369`
  (grupos `10369 1015 1023 1028 3003`), Termux `aarch64` → Debian `arm64`,
  rootfs `NOT_PRESENT`, 377 GB livres em `/data`.
- `RootStart` → `/data/local/RootStart`; `NonRootStart` → `$HOME/NonRootStart`.
- Launcher de mount namespace privado provisionado e executado.
- Termux: `python` 3.14 instalado via `pkg`; `termux-api` CLI 0.60.1.
- Apps: `com.termux.api` **não substituído** — a instalada tem assinatura diferente
  (`INSTALL_FAILED_UPDATE_INCOMPATIBLE`), então a 0.53.0 existente continua e é a
  usada; `com.phsphorus.lsa.x11` 1.03.01 (code 15) instalado; permissões concedidas
  (`com.termux` 14/23 + 4 especiais, `com.termux.api` 27/42 + 5, `lsa-x11` 3/5).
- Secret local do HALAgent gerado; relatório: **providers=20, backends=23,
  capabilities=34**.

### 5.3 Providers do rodin

`runtime/capability-framework/providers.tsv` (saída real):

```text
device.poco.rodin    DEVICE_SPECIFIC 100000 UNSUPPORTED STOPPED \
  capability.host.root;capability.chroot.rootfs \
  capability.device.poco.rodin;capability.gpu.mali.g720;capability.vendor.mediatek.dma-heap \
  missing capabilities: capability.chroot.rootfs
device.poco.rodin.io DEVICE_SPECIFIC  99000 AVAILABLE   STOPPED \
  capability.host.root;capability.device.host \
  capability.display.drm.card0;capability.display.dp.altmode;capability.audio.alsa;capability.touch.evdev \
  DRM card0 with DP-1, ALSA control device and Goodix evdev are present
```

- `device.poco.rodin.io`: **probe passou** — confirma `/dev/dri/card0` com `DP-1`,
  `/dev/snd/controlC0` e evdev `goodix_ts`.
- `device.poco.rodin`: **UNSUPPORTED pelo gate**, não por hardware. O provider exige
  `capability.chroot.rootfs` antes de rodar as próprias checagens; sem rootfs o
  probe para em "missing capabilities: capability.chroot.rootfs". As checagens que
  ele faria passam neste aparelho: `ro.product.model=POCO X7 Pro`,
  `ro.board.platform=mt6899`, `/dev/mali0` (10,282) e `/dev/dma_heap/mtk_mm` (248,2)
  presentes; o que falta é `/data/local/linux/bin/sh` (rootfs não provisionado).
- Nenhum dos dois aparece no `LSA Platform Report`: aquele relatório é centrado em
  backends e só mostra capacidades que algum backend requisita. `capability.device.poco.*`
  ainda não tem consumidor; a evidência fica no `providers.tsv`.

### 5.4 Bug encontrado e corrigido

No primeiro deploy, `install_bundled_apps` lia `manifest/APPS.tsv` no stdin do
laço; comandos Android chamados dentro do laço consumiam esse descritor e o laço
terminava após o primeiro app — `lsa-x11.apk` nunca era instalado, apesar de o
manifesto ter as duas linhas. Correção em `deploy/deploy.sh`: o manifesto passa a
ser lido no descritor 3 (`<&3` / `done 3<`) e o `pm install` recebe `</dev/null`.
Depois da correção, o log mostra `Android app already matches release:
com.phsphorus.lsa.x11`.

### 5.5 Limitações e pendências

- Rootfs Debian não provisionado (modo framework-only): todo backend que exige
  `capability.linux.chroot` fica `UNSUPPORTED`; provisionar exige `deploy.sh` completo
  (mínimo 2 GiB livres; há 377 GB) e `debootstrap`.
- `iw` não existe mais no repositório Termux (`Unable to locate package iw`), então
  a qualificação Wireless fica em modo diagnóstico (`android.wireless-*`).
- Aviso de SELinux: `ls -Z` não devolveu contexto com categoria; o deployer não
  reetiquetou os arquivos privados do Termux (seguiu adiante).
- O `lsa-mountns-arm64` usado é glibc estático, gerado só para este teste; o release
  oficial deve usar o build NDK de `tools/build_mount_namespace_helper.ps1`.
- Nenhum backend consome os providers do rodin ainda, então nenhuma linha nova da
  matriz de compatibilidade é justificável.

## 6. Próximos passos

O caminho LSA/chroot foi encerrado: Linux nativo no rodin exige kernel e ROM
próprios, não um backend de display. O registro completo das medições e dos
requisitos está em [RODIN-LINUX-NATIVO.md](RODIN-LINUX-NATIVO.md).

1. Não provisionar rootfs Debian de novo neste aparelho sem decisão explícita
   do dono.
2. Não registrar linha na matriz de compatibilidade até existir backend que
   consuma `capability.device.poco.rodin`/`.io`.
3. Reavaliar Hyprland/Omarchy só depois de existir caminho gráfico nativo
   (KMS/DRM e driver de GPU).
