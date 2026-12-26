# 浏览器卡死修复说明（2026-12-07）

## 问题
- 用「Web浏览器」打开 DeepSeek 网页版长对话时必现卡死，进程未崩溃但页面完全无响应。
- 实测卡死时 WPEWebProcess：RSS ~288MB + Swap ~266MB，主线程停在 `do_swap_page` / `blk_io_schedule`；系统 swap 用满 ~900MB。
- 触发内容：一条回答的「深度思考」(THINK) 片段有 45KB 数学公式，渲染后 DOM/排版内存暴涨，把 1GB 内存 + 1GB eMMC swap 打穿。

## 修复内容
1. **document-start 拦截历史消息响应**（`/userdisk/pen_file_chooser.c`）
   - 同时 hook `fetch` 和 `XMLHttpRequest`（DeepSeek 实际走 XHR）。
   - 对 `/api/v0/chat/history_messages` 响应中超过 600 字的 `THINK` 片段替换为占位文本，最终回答完整保留。
   - 实测该对话响应 54KB → 5KB，DOM 中 THINK 长度 45054 → 28。
2. **移除适得其反的 CSS**：`.ds-message{content-visibility:auto;contain:...}` 在 DeepSeek 自带虚拟列表上反而使滚动单步耗时 18ms→92ms，已删除；只保留关闭动画/backdrop-filter/will-change 的轻量规则。
3. **JSC 堆上限 550MB → 320MB**（`.../wpe-runtime/run.sh`），让 GC 在进程仍驻留内存时发生。
4. **禁用 DeepSeek 埋点**（collect-rangers/log-sdk/volces），减少网络与 JS 开销。
5. **HTTP 调试端口 bind 重试**（最多 12 秒），避免旧进程占用端口导致新实例调试失效。

## 验证结果（同一对话 5e45c32c）
| 指标 | 修复前 | 修复后 |
|---|---|---|
| WebProcess RSS | 288MB | 峰值 258MB，稳定 ~220MB |
| WebProcess Swap | 266MB | 0–12MB |
| 主线程状态 | D (do_swap_page) | 正常，无 D 状态 |
| 渲染帧率 | 0–6 fps | 52 fps |
| 连续滚动 | 卡死 | 16–22 fps（接近 24fps 上限） |
| 首页↔长对话往返 | 内存累积 | 257→255MB，无累积 |

12 条消息的多消息对话同样稳定（峰值 266MB，55fps）。

## 回滚
- 运行环境：`run.sh.bak.20261207-0140`（同目录），`libpenfilechooser.so.pre_gallery.bak`
- 系统侧：`/userdisk/libpenfilechooser.so.bak.20261201` 等
- 恢复后需重启浏览器 mini-app。

## 注意
- 仅对历史消息做 THINK 折叠；**新提问的实时深度思考仍完整显示**。
- 关闭思考折叠时，长对话仍可能回到卡死状态。
- 词典笔固件/小程序更新可能覆盖 `a/assets/wpe-runtime` 下的文件，更新后需重新部署。
- Mali GPU 仍保持禁用（加载/卸载 GPU 驱动会触发 rockchip_system_monitor 内核 oops）。
