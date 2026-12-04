# Linux nativo no rodin — o que foi tentado e por que não fecha

Status: **encerrado por decisão do dono (04/12/2026).** O rootfs Debian e a
sessão VNC foram removidos do aparelho; o backend `vnc-novnc` foi revertido do
fork. Este documento guarda as medições para não repetir o caminho.

Objetivo do dono: **Linux nativo no aparelho**, não uma sessão remota/VNC.

## 1. O que foi feito (03–04/12/2026)

1. Fork `Deivisan/LinuxSubsystemOnAndroid`, branch `rodin`.
2. Deploy `framework-only`: RootStart em `/data/local`, app X11 instalado,
   providers do rodin registrados (`device.poco.rodin`, `device.poco.rodin.io`).
3. Deploy completo: Debian trixie arm64 em `/data/local/linux`, usuário
   `deivi`, LXDE + Xvnc dentro do rootfs. X real confirmado (`xdpyinfo`,
   `xclock`, `xterm`), inclusive por VNC/noVNC no Chrome do aparelho.
4. `device.poco.rodin` saiu de `UNSUPPORTED` para `AVAILABLE` quando
   `capability.chroot.rootfs` passou a existir.

## 2. O bloqueio medido: o ROM não executa ART a partir do root

`/system/bin/app_process` (symlink para `app_process64`) **não executa classe
nenhuma** neste ColorOS 17 quando lançado por shell root:

```
CLASSPATH=/system/framework/svc.jar /system/bin/app_process /system/bin \
  com.android.commands.svc.Svc
# rc=0, nenhuma saída
```

Logcat mostra apenas:

```
D AndroidRuntime: >>>>>> START com.android.internal.os.RuntimeInit uid 0 <<<<<<
```

e nunca `Calling main entry`. Nada de "class not found". `dalvikvm64`
(`/apex/com.android.art/bin/dalvikvm64`) tem o mesmo comportamento.

Achado intermediário real: quando faltava `BOOTCLASSPATH`/`DEX2OATBOOTCLASSPATH`
o processo abortava com

```
Check failed: !location.empty() BOOTCLASSPATH and DEX2OATBOOTCLASSPATH must not be empty
```

Copiando essas variáveis de `/proc/$(pidof zygote64)/environ` o abort some,
mas o processo continua saindo com código 0 sem rodar a classe. Ou seja: o
bloqueio é do ROM, não de ambiente.

Consequência: o backend `display.termux-x11` não pode funcionar — é o
`CmdEntryPoint` (Java) que hospeda `libXlorie` e cria o socket
`/tmp/.X11-unix/X0`.

## 3. Por que o Linux nativo também não é possível sem kernel/ROM

| Item | Medição | Impacto |
|---|---|---|
| GPU | só blob `mali_kbase_mt6899_r49`; não existe `panthor`/`lima` para G720 | sem Mesa upstream; caminho gráfico dependeria de blob/hybris |
| DRM/KMS | `/dev/dri/card0` existe, mas **DRM master é do SurfaceFlinger** | compositor não assume a tela com o Android rodando |
| user namespace | `CONFIG_USER_NS=y`, `max_user_namespaces=42379`, mas `unshare -U` → **EPERM** | sem container rootless (Docker/Flatpak/bubblewrap) |
| `/dev` no chroot | rootfs não tem nós de dispositivo; `/dev/null` era arquivo comum | precisa bind mount de `/dev`, `/proc`, `/sys` a cada start |
| App window | `app_process` bloqueado (acima) | a sessão Linux não pode ser desenhada na janela de um app por esse caminho |
| KPM/KernelPatch | ausente na build `6.6.144-EVONIX-V4.6.1` | sem patch de função em runtime |
| SELinux | Enforcing | cada caminho novo exige política |
| Modem/câmera/energia | presos ao Android/vendor | trocar o userspace derruba telefonia, câmera e gestão de energia |

Resumo: para "Linux nativo" de verdade é preciso **recompilar o kernel e o
device tree** (KMS/DRM preemptível, driver de GPU compatível, user namespaces
de verdade, console/serial, energia) e decidir o modelo de boot (Linux direto
ou Linux convivendo com Android via KVM/hybris). Nada disso se resolve com
LSA, chroot ou backend de display.

## 4. Estado final no aparelho

- `/data/local/linux` (Debian) **removido**.
- Sessões Xvnc/websockify/LXDE **encerradas**; portas 5900–6080 livres.
- Bind mounts de `/dev`, `/proc`, `/sys` no rootfs **desmontados**.
- Backend `vnc-novnc` **removido** do fork e do deploy instalado.
- Permanece apenas o `framework-only` do LSA em `/data/local/RootStart`
  (sem rootfs, sem backend de display funcional, portanto inerte).
- Chrome no aparelho: a aba do noVNC deixa de responder (servidor removido).

## 5. O que faria sentido se o dono quiser retomar

1. Decidir o alvo: (a) Linux substituindo o Android no boot, ou (b) Android
   com Linux convivendo (KVM/hybris) — são projetos diferentes.
2. Para (a): kernel + dts próprios com KMS, GPU (panthor não cobre G720;
   avaliar blob ou driver vendor), modem e energia são o custo real.
3. Para (b): manter Android e expor superfícies via Binder/DRM lease; o
   bloqueio de `app_process` precisaria de correção no ROM ou de um serviço
   nativo no lugar.
4. Só depois reavaliar LSA/Hyprland/Omarchy.
