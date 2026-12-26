# 有道词典笔 X7 Pro 开发笔记（2026-12-24）

## 环境与路径

- Debian 12 (bookworm) arm64 chroot 根目录在 host 的 `/userdisk/debian`。
- 从 host shell 启动 chroot：
  - `/userdisk/apt.sh bash` 进入交互 shell
  - `/userdisk/apt.sh <命令> [参数...]` 执行单条命令
- 当前 agent/opencode 运行在该 Debian chroot 内，cwd 为 `/root`。
- host 根 `/` 是只读 erofs，通过 bind mount 暴露到 chroot 的 `/root/ydpen`（即 host `/`）；host 的 `/proc/1/root/...` 可从 chroot 访问 host 文件。
- host 可写分区（已由修复后的 `apt.sh` 挂载）：
  - host `/userdata` (ext4 `/dev/mmcblk0p11`) -> chroot `/userdata`、`/root/ydpen/userdata`
  - host `/userdisk` (ext4 `/dev/mmcblk0p12`) -> chroot `/userdisk`、`/root/ydpen/userdisk`
  - chroot `/data` 是指向 `userdata` 的符号链接，与 host `/data -> userdata` 一致；`/root/ydpen/data` 也已经是同样的符号链接。
- 修改 host 侧文件（尤其 `/userdisk/apt.sh`）请写 `/proc/1/root/userdisk/...` 并同步 chroot 副本（`/root/apt.sh`）。
- 旧的 chroot `/userdisk` 目录内容（之前存放的 `preserved/`、`term/`、截图等）已移动到 `/userdisk.chroot-old`（host `/userdisk/debian/userdisk.chroot-old`），未删除。
- **递归遍历注意**：chroot 根 `/` 位于 host `/userdisk/debian` 上，而 host `/userdisk` 又 bind 到 chroot `/userdisk`，因此 chroot 内 `/userdisk/debian/userdisk` 是同一挂载的别名循环。不要在 chroot 内对 `/userdisk` 做无排除的递归 `find`/`du`/`rg`（必要时排除 `/userdisk/debian`，或从 host 取路径）。

## chroot 启动脚本修复（`/userdisk/apt.sh`）

- host `/proc/1/root/userdisk/apt.sh` 与 chroot `/root/apt.sh` 已同步（内容一致，权限 755）。
- 原脚本只挂载 `proc/sys/dev/devpts` 并 bind `/` 到 `/root/ydpen`，chroot 内没有 `/userdata`，`/userdisk` 也不是 host 分区，`/root/ydpen/userdata`、`/root/ydpen/userdisk` 只是只读 erofs 的空目录。
- 现脚本新增：
  - 幂等的 `mount_once`（用 `/proc/mounts` 检查，避免重复叠加挂载）：`proc`、`sysfs`、`/dev`、`devpts`、`/dev/shm`、`/root/ydpen`（host `/`）
  - bind host `/userdata` -> chroot `/userdata`、`/root/ydpen/userdata`
  - bind host `/userdisk` -> chroot `/userdisk`、`/root/ydpen/userdisk`
  - chroot `/data -> userdata` 符号链接
  - 同步 host `/etc/resolv.conf`（host 上该文件实际是 `/tmp/resolv.conf` 的符号链接，copy 内容到 chroot 内普通文件）
- 防误用保护：如果在 chroot 内调用 `/root/apt.sh`，脚本检测到 `/` 与 `/proc/1/root/userdisk/debian` 是同一目录后，跳过 host 侧挂载，直接在当前 chroot 以 `HOME=/root`、`LANG/LC_ALL=C.UTF-8`、`TERM=xterm-256color` 等环境执行命令。
- 已实测：从 host 上下文调用 `chroot /proc/1/root /userdisk/apt.sh ...`，以及从 chroot 内调用 `/root/apt.sh ...`，重复调用无重复挂载；`/userdata`、`/userdisk`、`/data`、`/root/ydpen/userdata`、`/root/ydpen/userdisk`、`/root/ydpen/data`、`/dev/shm` 均可创建/删除文件，且 chroot 内写入的文件可在 host `/proc/1/root/...` 看到。
- 备份在 host `/userdisk/apt.sh.bak`、`apt.sh.bak1`。
- **2026-12-24 USB/MTP 修复后更新**：host 侧首次调用时现在先经静态 `/userdisk/ns-unshare` 执行 `unshare(CLONE_NEWNS)` + `MS_REC|MS_PRIVATE`，再以内部参数 `--_apt_sh_private_mount_ns_` 重新执行 `/userdisk/apt.sh`；所有 chroot 挂载只存在于该次调用的私有 mount namespace，不再污染 host `/userdisk` 的挂载树。进入 chroot 前会 `unset APT_SH_PRIVATE_NS`，避免旧版本环境变量泄漏导致误跳过隔离；调用方参数在进入 chroot 前恢复。`/userdisk/apt.sh` 与 `/root/apt.sh` 保持同步（md5 `d94be6455a4fe8e25b82b9da18e34b89`），备份在 `/userdisk/mtp_fix/backup/apt.sh.pre-ns-20261224`。

## USB 连接电脑无法打开 `/userdisk` 修复（2026-12-24）

- 根因：MTP 服务把 host `/userdisk` 作为存储根递归扫描；`/userdisk/debian` 是完整 Debian chroot，且旧版 `apt.sh` 曾在 host mount namespace 中把 `/userdisk` bind 到 `/userdisk/debian/userdisk`、`/userdisk/debian/root/ydpen/userdisk`，并在其下挂载 `proc/sys/dev`。MTP 数据库（`UbuntuMtpDatabase.h` 的 `parse_directory`）会递归目录并跟随符号链接、无循环检测，扫描到 `/userdisk/debian/userdisk/...` 时无限嵌套，最终导致 PC 端长时间打不开 `/userdisk`。排除 `/userdisk/debian` 后其余约 2.7 万文件、1900 目录，规模正常。
- 修复思路：让 MTP 服务运行在独立 mount namespace，并用空 tmpfs 覆盖 `/userdisk/debian`，只向 MTP 暴露干净的 `/userdisk`；同时让 `apt.sh` 的 chroot 挂载只存在于私有 namespace，从源头避免递归挂载污染。
- 新增/修改文件（均在 host `/userdisk`，chroot 内同一路径可见）：
  - `/userdisk/mtp_fix/ns-unshare.c` + 静态 arm64 可执行文件 `/userdisk/ns-unshare`：`unshare(CLONE_NEWNS)`、`mount(NULL, "/", NULL, MS_REC|MS_PRIVATE, NULL)`；`--mask-debian` 在 `/userdisk/debian` 上挂载 `tmpfs`（`size=4096,mode=000`），然后 `execvp` 目标程序。
  - `/userdisk/mtp_fix/mtp-server`：原 `/usr/bin/mtp-server` 副本（md5 `fb1c7f85603d5bd3a210593ca68089ab`，同 `mtp-server.orig`），保留原文件名以维持进程名/kill 匹配。
  - `/userdisk/mtp_fix/mtp-server-wrapper`：`exec /userdisk/ns-unshare --mask-debian /userdisk/mtp_fix/mtp-server "$@"`，通过 bind mount 覆盖只读 rootfs 的 `/usr/bin/mtp-server`。
  - `/userdisk/mtp_fix/mtp-server-start.sh`：唯一路径启动器，重定向 `/tmp/mtp.log` 后 exec wrapper。
  - `/userdisk/mtp_fix/S98usbdevice`：原 `/usr/bin/S98usbdevice` 副本（原版备份 `mtp_fix/backup/S98usbdevice.orig`），仅修改 `run_binary()`：BusyBox `start-stop-daemon` 会把 `--startas /bin/bash` 当作可执行文件匹配，系统只要已有任意 bash 进程就拒绝启动（报 `/bin/bash is already running`），导致 MTP 根本不起；改为 `--startas /userdisk/mtp_fix/mtp-server-start.sh`，bind mount 覆盖只读 rootfs 的 `/usr/bin/S98usbdevice`。
  - `/userdisk/skip_re/skip_login.sh`：保留全部 Wi-Fi/udhcpc 修复逻辑，并在 S99 启动 hook 中幂等 bind mount：`/usr/bin/mtp-server` <- `/userdisk/mtp_fix/mtp-server-wrapper`、`/usr/bin/S98usbdevice` <- `/userdisk/mtp_fix/S98usbdevice`（通过 `/proc/mounts` 检查）。若 mdev 在 S99 前已启动了一个仍在 host mount namespace 的旧 MTP 进程，脚本会检测 `/proc/$pid/ns/mnt` 与 `/proc/1/ns/mnt` 相同并用修复版 `S98usbdevice restart` 重启一次，确保 MTP 进入带 mask 的私有 ns。备份 `mtp_fix/backup/skip_login.sh.pre-mtp-20261224`。
  - `/userdisk/apt.sh` 与 `/root/apt.sh` 已同步使用私有 mount namespace（见上一节）。
- 当前 LIVE 状态（未重启也已生效）：已通过 host 根上下文手动 bind mount 上述两个文件；`/proc/1/mounts` 中可见 `/usr/bin/mtp-server`、`/usr/bin/S98usbdevice`，PID1 下无 `/userdisk/debian/*` 递归挂载（共 19 条基础挂载），S99 的旧 `skip_login.sh` 进程未重启但 Wi-Fi guard 仍在运行。重启后会由新版 `skip_login.sh` 自动重建两个 bind。
- 已实测验证：
  - `ns-unshare --mask-debian` 子进程内 `/proc/self/mountinfo` 显示 `/userdisk/debian` 为 `tmpfs rw,size=4k,mode=000`，`ls -A /userdisk/debian` 为 0 项；host `/proc/1/root/userdisk/debian` 内容完全未变。
  - 在 host PID1 mount namespace 下执行 `/usr/bin/S98usbdevice start`：`mtp-server` 在独立的 mount namespace 启动（如 `mnt:[4026532684]`，PID1 为 `mnt:[4026531840]`），最终 cmdline 为 `/userdisk/mtp_fix/mtp-server`，RSS ~4.3MB，`/proc/$pid/root/userdisk/debian` 为空，日志正常出现 `MTP server starting...` 和 `GGTTYY mtp is read only = 0`；执行 stop 后 UDC 清空、configfs `f1` 链接移除、进程退出，gadget 恢复停止态。
  - 从 host PID1 上下文经 `nsenter` 调用 `/userdisk/apt.sh`：进入 chroot 后 mount namespace 为新的私有 ns（非 PID1），`/proc/self` 正常，`/data -> userdata`，`/proc/1/mounts` 调用前后均为 19 条且无 `/userdisk/debian` 挂载。
  - 注：当前 opencode/agent 本身运行在一个用新版 apt.sh 建立的私有 chroot mount namespace 中（挂载数 10，不向 PID1 传播）；检查 host 真实挂载请读 `/proc/1/mounts`。MTP 测试时需进入 host PID1 namespace（例如临时静态 setns 助手）再执行 host 的 `/usr/bin/S98usbdevice`。
- 电脑端验证方法：将 USB 插入电脑，正常应能打开 MTP 设备中的 `/userdisk`（PC 端看到 `debian` 目录为空，chroot 被隐藏，其余数据可见）。若未识别，查看 `/proc/1/root/tmp/mtp.log`、`/proc/1/mounts` 中两个 bind 是否存在、`ps | grep mtp-server`，以及 `/sys/kernel/config/usb_gadget/rockchip/UDC`。
- 回滚：在 host PID1 namespace 中 `umount /usr/bin/mtp-server`、`umount /usr/bin/S98usbdevice`；用 `mtp_fix/backup/skip_login.sh.pre-mtp-20261224` 覆盖 `/userdisk/skip_re/skip_login.sh`，用 `mtp_fix/backup/apt.sh.pre-ns-20261224` 覆盖 `/userdisk/apt.sh` 并同步 `/root/apt.sh`，然后重启。原始 rootfs 二进制未被修改。测试日志见 `/userdisk/mtp_fix/verification-20261224.log`（原 `/tmp/mtp.log` 已备份并恢复）。

## RDFZ_Web 反复要求认证的修复

- 根因：`wifi-manager` 在 WiFi connected 事件（以及热点/休眠唤醒重连）里调用 BusyBox `udhcpc -i wlan0 ...`，而系统同时有 `dhcpcd`（`S41dhcpcd`）管理 `wlan0`。两个 DHCP 客户端会添加两个 IPv4：
  - dhcpcd 的地址（如 `172.18.164.60/20`，默认路由 `src`）是已通过门户认证的地址
  - udhcpc 从 `172.16.16.100` 新拿到的地址（如 `172.18.175.191/20`）在门户侧未认证，走它访问外网会被重定向到 `http://172.16.27.67:8080/portal/...`，导致每次重连/唤醒都像需要重新认证。
- 修复文件（持久化在 host `/userdisk`，也即 chroot `/userdisk`）：
  - `/userdisk/udhcpc-noop.sh`：空的 udhcpc default script（直接 `exit 0`），替代 `/usr/share/udhcpc/default.script`，让 udhcpc 不再改地址、路由、`/etc/resolv.conf`。
  - `/userdisk/skip_re/skip_login.sh`：由 `S99_run_test_scripts` 以 `&` 启动的持久化 hook。它把 `/userdisk/udhcpc-noop.sh` bind-mount 到 host `/usr/share/udhcpc/default.script`（rootfs 只读 erofs，必须用 bind mount），并运行一个 2 秒周期的守护循环：只保留 `ip -4 route show default dev wlan0` 中 `src` 指向的地址，删除 wlan0 上其它 IPv4 地址。
- 时序说明：`S01systeminit` 在启动早期就启动 wpa_supplicant/wifi-manager，而 `S99_run_test_scripts` 较晚执行 `skip_login.sh`。因此每次冷启动在 S99 之前仍可能短暂出现 udhcpc 地址；hook 启动后 2 秒内会删除它并完成 no-op bind。此后 no-op 挂载在当前内核生命周期内（含休眠/唤醒、WiFi 重连）一直有效，guard 循环补漏。
- 当前运行状态（2026-12-24 重启后已验证）：
  - `wlan0` 仅剩 dhcpcd 地址 `172.18.164.118/20`（重启/重连后地址可变，以默认路由 `src` 为准）
  - `http://connect.rom.miui.com/generate_204` 返回 204，`pen-netcheck.sh` 判定在线
  - 手动模拟 `udhcpc -i wlan0 -T 1 -t 2 -n -q -x hostname:ME81600009002960` 能拿到 lease，但不会再添加 IPv4（no-op 脚本生效）
  - host `/usr/share/udhcpc/default.script` 已确认是 `/userdisk/udhcpc-noop.sh` 单层 bind mount（在 host `/proc/1/mounts` 中可见），内容为 no-op
- 重启后检查命令（host 上下文）：
  - `ip -4 -o addr show dev wlan0`（应只有一个地址）
  - `ip -4 route show default dev wlan0`（`src` 即保留地址）
  - `grep ' /usr/share/udhcpc/default.script ' /proc/mounts`（在 chroot 内查 host 挂载表用 `/proc/1/mounts`）
  - `ps | grep skip_login`（S99 hook 应常驻，通常为父 shell + guard 子 shell 两个进程）
  - `md5sum /proc/1/root/userdisk/udhcpc-noop.sh /proc/1/root/usr/share/udhcpc/default.script`（应一致）
  - 若 `skip_login.sh` 需要手动重启测试，请在 host 根上下文执行（不要在 Debian chroot 内直接跑，否则路径解析到 chroot 的 `/usr/share/...`）：
    `chroot /proc/1/root /bin/sh /userdisk/skip_re/skip_login.sh &`
- 不要删除 `/userdisk/skip_re/skip_login.sh` 或 `/userdisk/udhcpc-noop.sh`，否则下次断线重连/唤醒会重新出现双 IP 和认证弹窗。

## PenTerm 9.4.7 显示与交互修复（2026-12-23/24）

- 9.4.7 无源码，采用 wrapper 覆盖方式：`Component.js.bin` 为编译后的 wrapper，原逻辑在 `Component947.js.bin`；wrapper 源码在 `/userdisk/penterm_fix_20261223/Component.wrapper.js`。
- 当前生产文件（2026-12-24 已部署并通过重启复验）：
  - `/userdisk/secondary/miniapp/data/mini_app/pkg/8001999000000001/a/Component.js.bin`：wrapper，md5 `6986eeb77af49f5289e3c1f25011431f`（同 `/userdisk/penterm_fix_20261223/Component.js.bin`）
  - 同目录 `Component947.js.bin`：非 debug 核心，md5 `9f2c528c4b47c33d56e562122693eee4`（同 `penterm_fix_20261223/ComponentCore.js.bin`，`DEBUG_TOUCH=false`，根高度 287px）
  - debug 核心 `penterm_fix_20261223/ComponentDebug.js.bin`（md5 `4cbf39ac6e0e258c8749a7da2ddc5f10`，`DEBUG_TOUCH=true`，会写 `/userdisk/term/touch.log`）仅供排查，不要留在生产；生产切换后 `/userdisk/term/touch.log` 已删除且不再生成。
  - 原始 9.4.7 备份：`penterm_fix_20261223/Component.js.orig-9.4.7.bin`（md5 `c1a7a4fff1b58370f4918b8666c906fe`）；`backup/` 存有前两版 wrapper（v1/v2）；`tools/` 存有 `jsfmc`、`runresult`、`moddump947`（原在 `/tmp`，已整理到持久目录）。
- 已修复问题：
  - 触摸坐标：框架派发给终端画面元素的 `pageX/pageY` 已是扣除 28px 顶栏后的局部坐标，原 `evPoint` 二次减 `TOP_BAR_H` 导致整体上移两行；wrapper 改为直接使用事件坐标。
  - 顶栏/输入栏/SSH 面板/历史常用列表按钮：该框架 `text` 的 `flex:1` 不生效，原布局会随状态/标题/输入长度漂移，且裸文字命中区小。wrapper 固定各区域宽度，给按钮加背景和 padding 并整体右对齐；列表 `▶` 保持原始大小不再加 padding，快捷键条按钮 padding 2px，两行按键分离不再连成一片。
  - `openKeyboard` 清除 `_suppressClick`，滑动后第一次点击输入框不再被吞；`onEditFinished` 识别 `editConfirmed:false` 取消回调，忽略未确认文本并恢复输入。
  - 四方向布局：0°/180° 宽屏展开快捷键条时 VT 用 10 行（160px）+ 两条 32px 键栏铺满 287px；90°/270°（tall）默认 28 列（224px）铺满底部空白，展开快捷键条时 21 列（168px）避免键栏溢出；`viewH = cols * 8`；历史/常用面板由 `syncPageRows` 按可用高度自动改为 5 行（展开键条）或 7 行（普通），翻页栏不溢出。
  - 触摸映射随 `viewH` 更新：tall 28 列时 rot270 `tap(500,100)` -> `col=20,row=32`；21 列时 -> `col=13,row=32`。
- 验证记录：wrapper 的离线布局值（四方向 cols/effRows/viewW/viewH/layout、键条展开/不展开、pageRows 5/7）与 wrapper + debug 核心下的四方向旋转/点击/面板/输入栏交互均已实测；2026-12-24 切生产核心后重启复验 rot0 默认界面铺满、日志 `[term-ui] attach ... cols=120 rows=14`、生产核心不再写 `touch.log`；收藏 4 条、历史 300 条。生产核心仅关闭 `DEBUG_TOUCH` 并应用根高配置，wrapper 逻辑不变。
- 重新编译 wrapper（需要时）：
  - 在临时目录放置 `Component947.js.bin`（可用原始核心或线上核心副本）和 `Component.wrapper.js`，运行：
    `LD_LIBRARY_PATH=/proc/1/root/usr/lib:/proc/1/root/lib:/proc/1/root/oem/YoudaoDictPen/output/libs /userdisk/penterm_fix_20261223/tools/jsfmc -o Component.js.bin -n Component.js Component.wrapper.js`
  - 离线渲染/方法探针测试可把 `Component.js.bin` 与 `runresult`、探针模块放到同一包目录用 `tools/runresult` 执行。
- 重启 miniapp 注意：`kill -9 $(pgrep -x miniapp)` 后 `runDictPen` 会自动拉起新 miniapp，但立即 `miniapp_cli start` 会 `Error connect`；需等新 `miniapp` 就绪（约 2–5 秒）后重试 `chroot /proc/1/root /usr/bin/miniapp_cli start 8001999000000001` 直到 `{"ret": 0}`。重启会杀掉 PenTerm 内前台 shell/TUI，但本 chroot 的 opencode 服务进程已 setsid 独立存活。
- 回滚：把 `Component.js.orig-9.4.7.bin` 复制回包目录的 `Component.js.bin`（原版不导入 `Component947.js`）即可；如需保留 wrapper 但退回旧版，可从 `backup/` 取旧 wrapper；生产核心始终用 `ComponentCore.js.bin`（非 debug）。
- 2026-12-24 已清理本次测试产生的 `/userdisk/*.png` 等截图、旧 `/userdisk/term/f*.png`（仅保留当前 shell 帧）、chroot `/tmp` 临时文件（保留 Bun 运行时映射库和活动 opencode socket）及 `/root/--help`、空 `/root/dev`；保留 `penterm_fix_20261223/final_screen_rot0.png` 作为生产复验截图。

## 文件管家重写为「文件管理」2.0.0（2026-12-24）

- 应用 `8001999000000002`（原文件管家）已卸载旧包并安装全新重写包 `/userdisk/filemgr_rewrite_20261224/dist/FileManager-2.0.0.amr`（30,142 B，manifest `appName:"文件管理"`, `version:"2.0.0"`，icon 为新绘 128×128 现代化图标）；安装目录 `/userdisk/secondary/miniapp/data/mini_app/pkg/8001999000000002/a/`。
- 源码/编译/打包/回滚与完整验证记录见 `/userdisk/filemgr_rewrite_20261224/NOTES.md`；最终验证截图在 `filemgr_rewrite_20261224/shots/`。
- 要点：界面/业务全部用全新 JS 重写并经 QuickJS `jsfmc` 编译（非旧包局部 patch）；纯黑深色卡片 + 青绿强调，52px 顶栏 + 235px 内容区占满 960×287；列表与预览用原生 `scroller` 连续滑动，无上页/下页；保留预览、后退/上级/刷新/跳转、重命名、新建文件夹、删除确认弹窗、系统键盘（`startTextEdit` + `textEditFinished` 解析含取消）、退出/toast；长文件名单行省略。
- 已实机验证：滑动/惯性、进入目录、图片与文本预览滚动、键盘重命名、新建文件夹、跳转、删除取消/确认、长文件名省略、上级/刷新、退出并重启动。测试目录 `/userdisk/0_filemgr2_test` 已清理；原始包备份在 `filemgr_rewrite_20261224/backup/pkg-orig-a/` 与 `/userdisk/Favorite/FileManager.amr`。
- 未触碰既有修复（skip_login/udhcpc、PenTerm、BROWSER_PERF_FIX 等）；耗电优化保持已放弃状态。
- 若需重新打包：`pack_amr.py` 必须传绝对路径（相对路径会落到 `/root/npu-lab` 下）；`build/index.js.bin` 需同时位于 `build/pages/index/index.js.bin`。

## RDFZ_Web 自动重新认证（2026-12-25）

- 目标：记住最近一次门户认证成功所用的账号/密码；当会话过期、流量被重定向到 H3C iMC 门户时自动用保存的凭据重新认证。
- 新增文件（host `/userdisk` 下，chroot 同名路径可见）：
  - `/userdisk/portal_auto/portal_auto.pl`：主程序（host `/bin/perl` 运行；目录 700、脚本 755；日志 `/userdata/applog/portal_auto.log`）。
  - `/userdisk/portal_auto/credentials`：JSON `{"username":"...","password":"..."}`，权限 600；尚未捕获/录入时不存在。
  - `/userdisk/portal_auto/state.json`：上次成功/尝试、失败退避、`63032` 冷却、凭据签名（600）。
  - `/userdisk/portal_auto/daemon.lock`、`daemon.pid`：单实例锁与 PID（600）。
  - 备份：`/userdisk/portal_auto/backup/skip_login.sh.pre-portal-20261225`（修改前 `skip_login.sh`）。
- 工作方式：
  - `daemon` 启动常驻 sniffer 子进程（`portal_auto_sniffer`，AF_PACKET 抓 `wlan0` 与 `172.16.27.67:8080` 的 TCP 流并按 seq 重组 HTTP 请求/响应），解析 `POST /portal/pws?t=li...` 表单，取 `userName` 与 `userPwd`（base64 解码）；只有同一连接的门户响应经 base64+URL 解码后 `errorNumber == "1"` 才原子写入 `credentials`（600）。日志不记录密码。
  - 主循环每 30 秒探测 `http://connect.rom.miui.com/generate_204`（异常时用 baidu 兜底，类似 `pen-netcheck.sh`）；仅当判定为门户拦截且 `iwgetid -r`/`wpa_cli` 确认当前 SSID 为 `RDFZ_Web` 才尝试登录。没有凭据时只等待（sniffer 继续监听），不提交请求。
  - 自动认证：GET `/portal/customPage/phLogin.jsp?ssid=RDFZ_Web`（移动 UA，解析隐藏字段并校验 `wlanssid=RDFZ_Web`），填入保存的 `userName`/`userPwd`（密码按页面 JS `imc_portal_function_base64` 规则标准 base64）后 POST `/portal/pws?t=li&ifEmailAuth=false`；响应 `errorNumber == "1"` 视为成功，1.5 秒后再探测确认在线。
  - 失败保护：解码后错误码 `63032`（密码错误/需验证码）立即暂停自动尝试 12 小时并写入 state，避免账号锁定/连续触发验证码；凭据文件变化（重新抓取或手工 `set-cred`）会自动清除冷却/失败状态；其他错误或网络失败按 60s 递增退避至 900s；不填写 `loginVerifyCode`。
- 启动接入：`/userdisk/skip_re/skip_login.sh` 在 `guard_loop` 前新增幂等启动块：读取 `daemon.pid`，若进程不存在则 `LC_ALL=C LANG=C setsid /bin/perl /userdisk/portal_auto/portal_auto.pl daemon </dev/null >/dev/null 2>&1 &`；原有 udhcpc bind/guard_loop、MTP bind/重启代码全部保留。
- 常用操作（host 根上下文直接执行，或从 Debian chroot 前加 `chroot /proc/1/root`）：
  - 状态：`/bin/perl /userdisk/portal_auto/portal_auto.pl status`
  - 探测：`/bin/perl /userdisk/portal_auto/portal_auto.pl probe`
  - 手工录入/更新凭据（推荐 stdin，避免密码进入命令行/历史）：`printf '%s\n' 'PASSWORD' | LC_ALL=C /bin/perl /userdisk/portal_auto/portal_auto.pl set-cred 'USERNAME' -`
  - 单次轮询（排查）：`LC_ALL=C /bin/perl /userdisk/portal_auto/portal_auto.pl once`
  - 重启守护：`kill $(cat /userdisk/portal_auto/daemon.pid)`，再执行 `LC_ALL=C LANG=C setsid /bin/perl /userdisk/portal_auto/portal_auto.pl daemon </dev/null >/dev/null 2>&1 &`
  - 日志：`/userdata/applog/portal_auto.log`；进程：`ps -ef | grep portal_auto`
- 验证状态（2026-12-25 08:49）：
  - 已用本地 fake portal/probe 实测：在线探测、门户重定向识别、表单解析（22 个命名隐藏字段含 `wlanssid`）、密码 base64 提交、`errorNumber=1` 成功与在线确认、`63032` 写入 12 小时冷却且第二次 `once` 不重复提交、`once`/`status`、单实例锁。
  - 已实测 sniffer 抓取 POST 与成功响应并写入凭据（在临时目录用 loopback fake portal 测试，临时数据已清理）；生产 sniffer 已监听 `172.16.27.67:8080`。
  - 生产 daemon 正在运行（父进程 `/bin/perl /userdisk/portal_auto/portal_auto.pl daemon` 与子进程 `portal_auto_sniffer`），当前在线；`/userdisk/portal_auto/credentials` 尚不存在（部署前 12-25 07:48 的成功登录未被抓取，浏览器中也无保存凭据）。下一次人工浏览器成功登录后应自动生成 `credentials`；此后日常会话过期可自动重登。捕获后可用 `status` 确认 `credentials=present`，下次门户拦截时日志应出现 `auto-login succeeded` 与 `verified online after auto-login`。
- 2026-12-26 复验与补充修复：
  - 07:43:39 冷启动后 daemon 正常被 `skip_login.sh` 拉起，探测到门户重定向；但此时 `/userdisk/portal_auto/credentials` 尚不存在（部署前的 12-25 07:48 登录没有被抓到，12-25 全天也未再发生浏览器登录），因此日志记录 `no stored portal credentials yet`，未能自动登录。随后 07:44:41 用户浏览器人工成功登录，sniffer 在真实门户上成功捕获并生成 `credentials`（`{"username":"<user>",...}`，600）；这解释了当天早上为什么仍手动登录了一次，也验证了真实浏览器登录抓取链路可用。
  - 同时发现冷启动竞态：`wifi-manager` 的首次 `udhcpc` 在 S99 应用 no-op bind 之前运行，仍添加了第二个地址（例如 `172.18.163.78`）和一条无 `src` 的 `proto boot` 默认路由；`dhcpcd` 的地址（如 `172.18.163.80`）由 `proto dhcp` 链路路由带上 `src`。旧 `guard_loop` 只看默认路由 `src`，取不到值时不清理，导致两个 IPv4 并存（流量走未认证地址时仍会被门户拦截）。已修改 `/userdisk/skip_re/skip_login.sh`：把清理逻辑抽为 `guard_once`，默认路由无 `src` 时回退到非默认路由的 `src`，再回退到 `ip -o addr` 的 `dynamic` 地址；并在启动 portal daemon 前先同步执行一次 `guard_once`。备份：`/userdisk/portal_auto/backup/skip_login.sh.pre-guard-fallback-20261226`。
  - 08:10 实测真实门户自动重登：手动删掉多余的 `172.18.163.78`，只保留 dhcpcd 的 `172.18.163.80` 后，门户立即拦截（`generate_204` 302）；daemon 在 08:10:16 用已保存凭据自动登录成功，日志 `auto-login succeeded as '<user>'`、`verified online after auto-login (HTTP 204)`，`state.json` 写入 `last_success` 且无冷却/失败；随后 `generate_204` 204，接口仅剩单地址。新的 guard 脚本已通过 `sh -n` 和 BusyBox `ip` 输出干跑验证；当前 `skip_login.sh` 进程仍为本次启动时的旧 guard，但单地址状态下无影响，下次重启自动启用新逻辑。
  - 09:12 重启复验发现启动时序问题：daemon 09:12:41 启动时 DHCP 尚未完成（dhcpcd 09:12:42 才拿到 `.128`），首轮探测失败后按固定 30 秒间隔等待；用户 09:12:55 打开浏览器访问页面被重定向到 `phLogin.jsp`，daemon 直到 09:13:12 才完成自动登录（09:13:14 验证 204）。自动登录本身成功，但 30 秒窗口会让重启后的首次访问仍看到登录页。已修改 `portal_auto.pl`：网络状态为 `offline` 时前 30 秒每 1 秒快速重试探测，之后每 5 秒重试；`online` 仍每 30 秒正常轮询（环境变量 `PORTAL_AUTO_OFFLINE_POLL_FAST/SLOW/FAST_WINDOW` 可调）。已用 mock 探测实测离线重试间隔约 1 秒且恢复 online 后正常记日志；09:18:31 已重启生产 daemon 加载新逻辑，当前单地址 `.128`、204 在线、凭据保留。
  - `guard_once` 的回退顺序调整为优先保留 dhcpcd 的 `dynamic` 地址（stock udhcpc 地址无 `dynamic` 标志），再回退到链路路由 `src`；已通过 `sh -n`。
- 回滚：删除 `skip_login.sh` 中 `PORTAL_AUTO=...` 启动块（或恢复 `backup/skip_login.sh.pre-portal-20261225`），执行 `kill $(cat /userdisk/portal_auto/daemon.pid)`，按需删除 `/userdisk/portal_auto`；guard 清理回退可恢复 `backup/skip_login.sh.pre-guard-fallback-20261226` 或仅保留原 `guard_loop`；不涉及现有其他修复。

## 已放弃的耗电优化

- 用户已明确**放弃耗电修复**：相机断电、日志降噪、蓝牙栈等省电方案全部不再应用，不要再尝试。
- 保留现有浏览器性能修复 `/userdisk/BROWSER_PERF_FIX.md` 及 `BROWSER_PERF_FIX.md` 中记录的相关改动，不要覆盖/破坏。

## 常用排查命令

- 当前 Wi-Fi 地址/路由：`ip -4 -o addr show dev wlan0`、`ip -4 route show`
- 认证探测：`curl -sS -m 8 -o /dev/null -w '%{http_code} %{local_ip}\n' http://connect.rom.miui.com/generate_204`
- Wi-Fi 管理器日志：`/userdata/applog/wifimgr.log`
- 系统日志：`/userdata/syslog/messages`
- chroot host 路径：`/proc/1/root/userdisk`、`/proc/1/root/userdata`
