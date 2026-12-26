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

## 已放弃的耗电优化

- 用户已明确**放弃耗电修复**：相机断电、日志降噪、蓝牙栈等省电方案全部不再应用，不要再尝试。
- 保留现有浏览器性能修复 `/userdisk/BROWSER_PERF_FIX.md` 及 `BROWSER_PERF_FIX.md` 中记录的相关改动，不要覆盖/破坏。

## 常用排查命令

- 当前 Wi-Fi 地址/路由：`ip -4 -o addr show dev wlan0`、`ip -4 route show`
- 认证探测：`curl -sS -m 8 -o /dev/null -w '%{http_code} %{local_ip}\n' http://connect.rom.miui.com/generate_204`
- Wi-Fi 管理器日志：`/userdata/applog/wifimgr.log`
- 系统日志：`/userdata/syslog/messages`
- chroot host 路径：`/proc/1/root/userdisk`、`/proc/1/root/userdata`
