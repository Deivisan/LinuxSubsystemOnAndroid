# rodin — POCO X7 Pro (MediaTek MT6899 / Dimensity 8400-Ultra)

Status: **perfil medido, LSA nunca executado neste aparelho.**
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

- Pacote `com.termux` instalado, mas `files/home` **vazio**: o bootstrap do Termux
  precisa ser refeito antes de qualquer deploy do LSA.
- Chroot Arch Linux ARM já operante (é onde o host OpenBot roda); o LSA assume
  Termux como camada de execução, então os dois caminhos precisam ser reconciliados.
- O host OpenBot roda no mesmo aparelho: qualquer teste que derrube tela, toque ou
  rede derruba também a sessão do agente.

## 5. Próximos passos

1. Reconstruir o Termux (`files/home`) e instalar Termux:API + Termux:X11.
2. Deploy do LSA em modo framework-only e rodar `lsectl` para ver os providers
   subindo neste aparelho.
3. Registrar a primeira evidência real na matriz de compatibilidade — só depois disso
   alguma linha do rodin pode sair de "não testado".
4. Só então avaliar Hyprland/Omarchy sobre o caminho gráfico genérico.
