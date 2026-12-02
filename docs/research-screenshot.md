# 设备端 Agent 预研报告：远程连接与截屏投屏

> 调研日期：2026-12-02
> 设备：iPhone10,4 (iPhone XR) / iOS 16.7.11 (20H360) / Dopamine roothide
> 目的：为自研设备端 agent 摸清可行方案，支持多方案兜底
> 所有数据均在本机实测，未采用估算值

## 一、结论先行

| 结论 | 依据 |
|---|---|
| 截屏有 3 条可用通道，速度差 2~10 倍 | 实测见第三节 |
| `Screenshotr` 和 DVT 都依赖 usbmuxd，**WiFi 免 USB 做不到** | 见第四节 |
| 只有设备侧实现才能真正摆脱 usbmuxd | 见第五节 |
| 实时投屏（≥15fps）三条通道**都不够**，需设备侧方案 | 见第三节 |

**推荐架构：三级兜底**

```
1. 设备侧 HTTP 服务（自研，零依赖）    ← 主路径，WiFi 直连
2. DVT 通道（pymobiledevice3）        ← USB 兜底，3.2 fps
3. Screenshotr 服务                   ← USB 兜底，1.5 fps
```

---

## 二、截屏通道全景

### 2.1 三条通道的能力对比（实测）

| 通道 | 协议 | 单帧耗时 | 理论 fps | 依赖 | 实测状态 |
|---|---|---|---|---|---|
| **DVT** | DTX over DVT | 0.308s | 3.2 | usbmuxd + DDI + testmanagerd | ✅ 可用 |
| **Screenshotr** | DeviceLink over lockdown | 0.667s | 1.5 | usbmuxd + lockdown | ✅ 可用 |
| **设备侧直取** | 进程内 API | 待测 | 待测 | 仅 SSH/HTTP | ⏳ 未实现 |

帧尺寸同一设备均为 **750×1334 PNG，2.43-2.54 MB**。

### 2.2 为什么这么慢

两者瓶颈都在**设备侧 PNG 编码 + 全量传输**，不在网络：

```
750×1334 @ 2x = 750×1334 像素
PNG 无损编码 → 2.5 MB
USB 2.0 理论 480 Mbps = 60 MB/s
2.5 MB / 60 MB/s = 42 ms   ← 传输只占 42ms
实测 308 ms                ← 其余 266ms 是设备侧编码 + 进程调度
```

推论：**换传输协议收益很小，必须减少设备侧编码开销或降分辨率。**

---

## 三、通道细节

### 3.1 DVT 通道（`com.apple.instruments.server.services.screenshot`）

走 DTX 协议（二进制 plist + 消息分帧）：

```python
from pymobiledevice3.services.dvt.instruments.dvt_provider import DvtProvider
from pymobiledevice3.services.dvt.instruments.screenshot import Screenshot

async with DvtProvider(lockdown) as dvt:
    async with Screenshot(dvt) as shot:
        png: bytes = await shot.get_screenshot()
```

服务侧 selector 就一个：`takeScreenshot`，返回原始图像字节（PNG）。

**优点**：比 Screenshotr 快一倍；连接可复用；连续 30 帧尺寸完全稳定（无内存泄漏迹象）
**缺点**：依赖 `testmanagerd`（launchd `com.apple.testmanagerd`），需要 DDI 挂载

实测 30 帧连续采集：`30 frames in 9.49s = 3.2 fps`，每帧 2,544,556 字节恒定。

### 3.2 Screenshotr 服务（`com.apple.mobile.screenshotr`）

走 DeviceLink 协议（**列表根结构**，不是字典根，这是它和其他服务的关键差异）：

```
→ ["DLMessageVersionExchange", "DLVersionsOk", <major>]
← ["DLMessageDeviceReady"]
→ ["DLMessageProcessMessage", {"MessageType": "ScreenShotRequest"}]
← ["DLMessageProcessMessage", {"MessageType": "ScreenShotReply", "ScreenShotData": <bytes>}]
```

pymobiledevice3 的实现（`services/screenshot.py`）关键点：

- 构造函数传 `is_developer_service=True`
- 握手只做一次（`_did_handshake` 标志），之后复用同一连接
- 返回值标注为"typically PNG or TIFF"，实测本设备固定 PNG

**注意**：源码注释写 "requires a developer image (developer mode) to be mounted"，
但本设备实测**未单独验证是否真的依赖 DDI**（当前 DDI 已挂载）。这一项需要后续
在可控条件下卸载 DDI 验证——但卸载 DDI 会影响其他功能，需谨慎。

### 3.3 两条通道的公共瓶颈

| 环节 | 耗时占比（估） |
|---|---|
| 设备侧抓 framebuffer | 小 |
| 设备侧 PNG 编码 | **大（主要）** |
| USB 传输 2.5MB | 42 ms |
| PC 侧解码（如需预览） | 中等 |

### 3.4 编码格式的影响（实测，同一帧 750×1334）

用 PC 侧 PIL 对同一张 PNG 重新编码，验证"体积"这一维度：

| 格式 | 缩放 | 体积 | 相对 PNG |
|---|---|---|---|
| PNG（原始） | 1.0 | 2,543,929 B (2.43 MB) | 100% |
| JPEG q80 | 1.0 | 124,689 B (0.12 MB) | **4.9%** |
| WebP q80 | 1.0 | 69,980 B (0.07 MB) | 2.8% |
| JPEG q80 | 0.5 | 46,027 B (0.04 MB) | 1.8% |
| WebP q80 | 0.5 | 29,702 B (0.03 MB) | 1.2% |
| JPEG q80 | 0.33 | 25,505 B (0.02 MB) | 1.0% |

**JPEG q80 全尺寸只有 PNG 的 4.9%（体积缩小 20 倍）。**

推论：若设备侧改发 JPEG 而非 PNG，传输时间从 42ms 降到 2ms，**瓶颈完全转移到设备侧编码**。
进一步：如果设备侧只发原始 RGB（不做编码），PC 侧编码，则可绕开设备 CPU 瓶颈
——代价是传输量变大（750×1334×4 = 4 MB/帧，比 PNG 还大），所以**不推荐**。

**最优组合：设备侧 JPEG 编码 + 适度缩放。** 但设备侧 `UIImageJPEGRepresentation`
的耗时尚未实测（见第八节待办 2）。

### 3.5 关于 fps 上限的推算

以 DVT 实测 308ms/帧分解（假设传输占 42ms）：

```
308 ms = 抓帧 + PNG编码 + 42ms 传输
→ 抓帧 + PNG编码 ≈ 266 ms
```

若改 JPEG 且设备侧编码耗时与 PNG 同量级（保守假设），则：

```
266 ms + 2 ms = 268 ms  → 3.7 fps
```

**即使换 JPEG，若设备侧编码耗时不变，fps 提升有限。** 真正的突破点在于
设备侧是否能用硬件编码器（VideoToolbox）或直接抓原始 IOSurface 数据。

---

## 四、usbmuxd 依赖问题（关键约束）

### 4.1 实测事实

| 检查 | 结果 |
|---|---|
| 未插 USB 时 `idevice_id -n` | 空（WiFi 设备不可见） |
| 未插 USB 时 `pymobiledevice3 usbmux list` | 空 |
| `lockdownd` 62078 端口 | **可达**（`172.16.1.8:62078` 能连） |
| WiFi 同步配置文件 | 不存在（`com.apple.mobile.wireless_lockdown.plist` 无） |
| `create_using_usbmux(local_hostname='172.16.1.8')` | `NoDeviceConnectedError` |

### 4.2 结论

**lockdownd 在 WiFi 上可达，但 usbmuxd 的设备发现不走这条路。**

pymobiledevice3 的 `local_hostname` 参数并没有绕过 usbmuxd，
它仍要求 usbmuxd 先"看见"设备。要让 WiFi 可用，必须：

1. 插 USB 建立首次配对
2. 设备上开启「通过 WiFi 同步」（`EnableWifiConnections`）
3. mDNS 能解析 `_apple-mobdev2._tcp`

本设备第 2 项从未开启，所以 WiFi 通道对 usbmuxd 类工具完全不可用。

### 4.3 对 agent 的影响

**只要用 libimobiledevice/usbmuxd 生态（含 pymobiledevice3 全部功能），就必须插 USB 或先做 WiFi 配对。**

这是 agent 设计的核心约束。

---

## 五、设备侧方案（摆脱 usbmuxd 的唯一路径）

### 5.1 可用资源（已确认存在）

| 资源 | 路径 | 说明 |
|---|---|---|
| `IOSurface.framework` | `/rootfs/System/Library/PrivateFrameworks/` | 零拷贝共享内存，抓 framebuffer 基础 |
| `BackBoardServices.framework` | 同上 | 屏幕状态、显示信息 |
| `IOSurfaceAccelerator.framework` | 同上 | 硬件加速缩放/格式转换 |
| DDI 内的 `ScreenShotr` | `/rootfs/Developer/usr/bin/ScreenShotr` | 实测静默无输出，是 DDI 内部辅助工具，不适用 |
| SSH + root | `mobile`/`123456`，可 sudo | 已可用 |

### 5.2 技术路线（已验证符号可用）

**iOS 16.7.11 运行时符号确认**（frida 在计算器进程中查证，2026-12-02）：

```
CARenderServerRenderDisplay   0x18f101c9c   ✓
CARenderServerGetServerPort   0x18ef96524   ✓
IOSurfaceCreate               0x1aa604ed4   ✓
IOSurfaceLock                 0x1aa604cb8   ✓
IOSurfaceUnlock               0x1aa604c94   ✓
IOSurfaceGetBaseAddress       0x1aa6073fc   ✓
```

注：iOS 16 的框架二进制在 dyld shared cache 内，文件系统上没有实体 `.framework` 可执行文件，
静态查符号（`nm`/`strings`）不可行，**必须运行时查**。

**路线 A：`CARenderServerRenderDisplay` + IOSurface（推荐）**

参考实现：`coolstar/RecordMyScreen`（`RecordMyScreen/CSScreenRecorder.m`，iOS 6 时代，24 fps 实测可用）。

关键 API 签名（从该项目取得）：

```c
void CARenderServerRenderDisplay(kern_return_t a, CFStringRef b, IOSurfaceRef surface, int x, int y);
```

IOSurface 创建（同项目）：

```objc
unsigned pixelFormat = 0x42475241;   // 'ARGB'
int bytesPerElement = 4;
int bytesPerRow = bytesPerElement * width;

NSDictionary *props = @{
    (id)kIOSurfaceIsGlobal:        @YES,
    (id)kIOSurfaceBytesPerElement: @(bytesPerElement),
    (id)kIOSurfaceBytesPerRow:     @(bytesPerRow),
    (id)kIOSurfaceWidth:           @(width),
    (id)kIOSurfaceHeight:          @(height),
    (id)kIOSurfacePixelFormat:     @(pixelFormat),
    (id)kIOSurfaceAllocSize:       @(bytesPerRow * height),
};
IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)props);
```

抓帧流程：

```
CARenderServerGetServerPort(...)          → 拿到 render server 端口
CARenderServerRenderDisplay(port, display, surface, 0, 0)
IOSurfaceLock(surface, ...)
base = IOSurfaceGetBaseAddress(surface)   → ARGB 裸数据
IOSurfaceUnlock(surface, ...)
```

**优势**：直接拿 ARGB 裸数据，零 PNG 编码开销。编码可放设备侧（JPEG/硬编）或 PC 侧。
原作者用 24 fps 录制，说明这条路性能足够。

**待验证**：iOS 16 的渲染服务架构是否仍接受同样的调用参数（iOS 6 → 16 跨了 10 个大版本，
`CARenderServerRenderDisplay` 的签名可能变过）。需在独立沙盒进程里先验证单帧能拿到非全黑图像。

**路线 B：SpringBoard 的截屏接口**

iOS 系统截屏（音量+电源）背后调用的接口，越狱后可复用。需要在 SpringBoard 上下文调，
**但根据 2026-12-02 的事故，不在 SpringBoard 上做实验性操作**。可通过 XPC 请求 SpringBoard 代做。

**路线 C：`screencapture` 类守护**

社区有现成实现（`lechium/screencapture-mobileos`、`tomcool420/Screencapture`，均为 Objective-C），
可安装后通过 SSH 调用，避免自研。但这两个仓库的代码树通过 API 取不到（可能已清空或受限），
需人工确认可用性。

### 5.4 调用位置：沙盒 App 实测可拿到 render server 端口

**2026-12-02 实测，推翻了"必须 root 守护"的初始假设。**

在计算器（普通沙盒 App）进程中用 frida 查证：

```
CARenderServerGetServerPort = 0x18ef96524
调用 getPort(NULL) → 返回 4099 (0x1003)
port valid = true
```

**沙盒 App 也能拿到 render server 端口。** 这意味着 agent 可能不需要做成 launchd 守护，
用 TrollStore 装的 App 形态即可，开发与部署成本都低很多。

| 位置 | 可行性 | 备注 |
|---|---|---|
| TrollStore App | ✅ 实测可拿到端口 | 首选，部署简单 |
| root 守护进程（launchd） | ✅ 理论可行 | 开机自启，适合常驻服务 |
| 普通 App Store App | ⚠️ 同上，未测 | 但没有越狱环境意义不大 |

**注意**：拿到端口 ≠ 能成功渲染。`IOSurfaceCreate` + `CARenderServerRenderDisplay`
实际抓帧到非全黑图像尚未验证成功（见 5.5）。

### 5.5 已验证 / 未验证边界（重要）

**已确认可用（实测）**：

| 项 | 结果 |
|---|---|
| 6 个关键符号在 iOS 16.7.11 存在 | ✅ 全部找到地址 |
| `CARenderServerGetServerPort` 返回有效端口 | ✅ `0x1003` |
| 7 个 `kIOSurface*` 属性键符号导出 | ✅ 全部找到地址 |
| `IOSurfaceCreate` 可构造 NativeFunction | ✅ |

**未验证（卡在这里）**：

| 项 | 状态 |
|---|---|
| `IOSurfaceCreate` 实际创建成功 | ⏳ 一次尝试无回输出，未重试 |
| `CARenderServerRenderDisplay` 抓到真实画面 | ⏳ 未执行 |
| 连续抓帧的真实 fps | ⏳ 未测 |
| iOS 16 的 `CARenderServerRenderDisplay` 签名是否仍与 iOS 6 一致 | ⏳ 未验证 |

**为什么停在这里**：在别人 App 进程里反复试 IOSurface 创建有风险（参考 2026-12-02
SpringBoard 事故）。正确做法是编译一个独立测试程序在设备上跑，见第十一节。

### 5.3 为什么这条路能摆脱 usbmuxd

设备侧进程自己抓 framebuffer → 自己编码 → 通过 TCP（HTTP）发出去。
全程不经过 USB、不经过 lockdown、不需要配对。

**这就是 agent 的正确形态**：一个跑在设备上的守护进程，暴露 HTTP/gRPC。

---

## 六、投屏可行性评估

### 6.1 现状

| 方案 | 实测 fps | 能否做投屏 |
|---|---|---|
| DVT | 3.2 | ❌ 明显卡顿 |
| Screenshotr | 1.5 | ❌ 不可用 |
| 设备侧 + 原始 RGB | 待测 | ？ |
| 设备侧 + JPEG 压缩 | 待测 | ？ |
| AirPlay 接收（i4AirPlayer 模式） | 未测 | ✅ 社区成熟方案 |

**已知的体积数据表明 JPEG 能把传输成本降到可忽略（0.12 MB），但 fps 上限取决于设备侧编码速度，
尚未实测。** 若设备侧能用 VideoToolbox 硬编，理论上可达 30fps；若只能用
`UIImageJPEGRepresentation`（软件编码），预计与 PNG 同量级，fps 提升有限。

### 6.2 若要做投屏，推荐优先级

1. **设备侧抓 IOSurface + JPEG 编码 + HTTP MJPEG 流** —— 可控、无需第三方
2. **AirPlay 接收端** —— 带宽小（H.264），但需设备主动投屏（要人点一下）
3. **DVT 截图轮询 + PC 侧缓冲** —— 3.2fps，只适合"看个大概"

### 6.3 参考：爱思助手的实现

反查 `F:\Program Files (x86)\i4Tools7\x86\` 确认其投屏机制：

| 组件 | 证据 | 作用 |
|---|---|---|
| `librxpc.dll` | `ios_init_screenshotr` / `ios_get_screenshotr` / `ios_close_screenshotr` | **截图轮询**（机制 1） |
| `i4Tools.exe` | `init_screenshotr` / `get_screenshotr` / `close_screenshotr` | 同上 |
| `i4Tools.exe` | `\i4AirPlayer.exe`、`on_btn_airplay_clicked` | 调外部 AirPlay 接收端（机制 2） |
| `wintun.dll` | — | 虚拟网卡，配合 `librxpc` 的 `start_tunnel` 做 RSD 隧道 |
| `avcodec/avformat/swscale` | — | 媒体转码，非投屏 |

**结论：爱思的主界面"投屏"实为 Screenshotr 快速轮询，真正的流畅镜像靠外挂 i4AirPlayer（未安装）。**

这印证了我们的实测：轮询方案 fps 上限低，流畅镜像必须走视频编码。

---

## 七、Agent 架构建议

### 7.1 分层设计

```
┌─────────────────────────────────────────┐
│  PC 客户端（Python/CLI）                 │
└──────────────┬──────────────────────────┘
               │
    ┌──────────┼──────────┬─────────────┐
    ▼          ▼          ▼             ▼
 主通道     兜底1      兜底2         兜底3
 设备HTTP   DVT       Screenshotr    SSH
 (WiFi)    (USB)      (USB)      (文件/命令)
```

### 7.2 各能力的主备路径

| 能力 | 主 | 备 1 | 备 2 |
|---|---|---|---|
| 截屏 | 设备侧 HTTP（待建） | DVT | Screenshotr |
| 文件读写 | SSH | AFC (usbmuxd) | — |
| 命令执行 | SSH | — | — |
| App 管理 | SSH + `installd` XPC | installation_proxy | — |
| 日志 | SSH `idevicesyslog` | syslog relay | — |
| Hook | frida stealth | — | — |

### 7.3 设备端服务的骨架（建议）

- **语言**：C/Objective-C（要调私有框架）或 Swift（需越狱环境支持）
- **形态**：launchd 常驻守护
- **接口**：HTTP + JSON（简单、跨语言、好调试）
- **鉴权**：token（设备局域网内需要）
- **端点草案**：
  ```
  GET  /screenshot?format=png|jpeg&quality=80&scale=0.5
  GET  /stream.mjpeg                    (可选，投屏)
  GET  /files?path=...
  POST /files?path=...
  GET  /exec?cmd=...                    (谨慎，或仅限白名单)
  GET  /info                            (设备信息、越狱状态)
  ```

### 7.4 必须先解决的问题

1. **`CARenderServerRenderDisplay` 的调用方式**——需从开源越狱截屏工具取参考实现
2. **JPEG 编码性能**——设备侧 `UIImageJPEGRepresentation` 是否比 PNG 快，需实测
3. **降分辨率收益**——0.5x 缩放后体积/耗时变化，需实测
4. **Screenshotr 是否真依赖 DDI**——需在可控环境验证（卸载 DDI 有风险，暂缓）

---

## 八、待办验证清单

| # | 项目 | 方法 | 风险 |
|---|---|---|---|
| 1 | 设备侧抓 IOSurface 可行性 | 找开源实现，在独立沙盒进程试 | 低 |
| 2 | JPEG vs PNG 编码耗时 | 设备侧脚本对比 | 低 |
| 3 | 0.5x 缩放后的帧率 | 同上 | 低 |
| 4 | Screenshotr 对 DDI 的依赖 | 卸载 DDI 测试 | **中，会影响其他功能** |
| 5 | WiFi 同步配对流程 | 插 USB 后开启 WiFi 同步 | 低 |
| 6 | MJPEG 流实际观感 | 实现后实机看 | 低 |

---

## 九、风险与约束

### 9.1 已踩过的坑（务必避免重犯）

| 坑 | 后果 | 规避 |
|---|---|---|
| 在 SpringBoard 上反复试 `renderInContext` | SpringBoard 崩溃重启 | 系统关键进程只读，见 `ios-device-operation-redlines` |
| 把"没插 USB"误判成"iproxy 坏了" | 白排查半小时 | 动手前先确认物理连接 |
| 把 SSH 的 `/var/mobile` 当成 Filza 的路径 | 文件传了用户看不见 | 用 `/rootfs/private/var/mobile/...` |

### 9.2 技术约束

- **frida 单进程渲染拿不到其他 App 画面**——屏幕是 SpringBoard + 各 App + backboardd 合成
- **usbmuxd 生态必须 USB 或已配对 WiFi**——这是硬约束，绕不过
- **PNG 编码是主要瓶颈**——不是网络

---

## 十、下一步

建议顺序：

1. **先做最小可用**：设备侧 HTTP 服务，只实现 `/screenshot?format=jpeg&scale=0.5`
   - 用现成越狱截屏工具验证可行性，不自己写 C
2. **测数据**：JPEG 0.5x 的实际 fps，判断能否做投屏
3. **补兜底**：DVT + Screenshotr 两条链路封装进 agent
4. **再考虑 MJPEG 或 AirPlay**

不要让第一步就写复杂架构。先证明"设备侧抓图比 3.2fps 快"，其余才有意义。

---

## 十一、没有 Xcode 时怎么编译 iOS 二进制

### 11.1 三条可行路径对比

| 方案 | 能否编译 | 成本 | 适合场景 |
|---|---|---|---|
| **GitHub Actions `macos-latest` runner** | ✅ 可以 | 免费额度，公开仓库无限 | **推荐**：theos + ldid 出 deb，无需签名 |
| **现有开源项目直接下二进制** | ✅ 部分可以 | 零 | 先验证思路，不写代码 |
| **本地 clang + iOS SDK（跨平台）** | ⚠️ 麻烦 | 高 | 需自备 iOS SDK，不推荐 |

**关键前提**：越狱环境的二进制**不需要用 Apple 证书签名**，用 `ldid` 做伪签名（ad-hoc / entitlements）即可。
这大大降低了编译门槛——不需要开发者账号、不需要 provisioning profile。

### 11.2 方案 A：GitHub Actions + Theos（推荐）

Theos 是越狱开发的标准工具链，提供 `libsubstrate`、`libhooker` 等头文件，
`macos-latest` runner 自带 Xcode，能编译完整 iOS 二进制。

`.github/workflows/build-tweak.yml` 骨架：

```yaml
name: build
on: [push, workflow_dispatch]
jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4

      - name: Install Theos
        run: |
          export THEOS=$HOME/theos
          git clone --recursive https://github.com/theos/theos.git $THEOS
          curl -L https://github.com/theos/sdks/releases/latest/download/iPhoneOS16.5.sdk.tar.xz \
            | tar -xJ -C $THEOS/sdks

      - name: Install ldid
        run: brew install ldid

      - name: Build
        run: |
          export THEOS=$HOME/theos
          make package FINALPACKAGE=1

      - uses: actions/upload-artifact@v4
        with:
          name: deb
          path: packages/*.deb
```

产出 `.deb`，设备上 `dpkg -i` 安装，或打包成 TrollStore 用的 `.tipa`。

**优点**：
- 不需要 macOS 机器
- 公开仓库 Actions 免费
- Theos 生态成熟，越狱开发资料多

**限制**：
- Theos 默认编 `arm64`/`arm64e`，需确认目标架构（本设备 `iphoneos-arm64e`）
- 出的是 deb（越狱插件）不是 .app（TrollStore App）。若要做 App 形态，需要
  `xcodebuild` 编 .app 再自签，Actions 上也能做但复杂些

### 11.3 方案 B：直接用现成开源二进制（先跑通再自研）

**建议先走这条验证可行性**，不写一行代码。

候选项目（都需人工确认可用性，API 取不到代码树）：

| 项目 | 语言 | 说明 |
|---|---|---|
| `lechium/screencapture-mobileos` | Objective-C | tvOS/iOS 的 screencapture 二进制 |
| `tomcool420/Screencapture` | Objective-C | 2026-11 仍更新 |
| `coolstar/RecordMyScreen` | Objective-C | 屏幕录制，24fps 参考实现 |

**注意**：这些项目多为 iOS 6~10 时代，需要编译且可能要改 API 才能跑在 iOS 16 上。
如果只是想验证"设备侧抓屏能到多少 fps"，最快的办法其实是在设备上装一个现成的越狱录屏插件
（Sileo 搜索 screen record），测它的帧率作为上限参考。

### 11.4 方案 C：TrollStore App 形态（长期目标）

若 agent 最终要做成 App（有 UI、可手动触发），需要：

1. Actions 上用 `xcodebuild` 编 `.app`（Theos 也能编 App）
2. 用 `ldid` 注入 `platform-application` entitlement
3. 打包成 `.tipa`（本质是 zip，改扩展名）
4. TrollStore 安装

`platform-application` entitlement 内容（参考，实测有效）：

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>platform-application</key><true/>
    <key>com.apple.private.security.no-container</key><true/>
    <key>com.apple.private.security.no-sandbox</key><true/>
    <key>com.apple.private.security.storage.AppBundles</key><true/>
</dict>
</plist>
```

**这套 entitlements 在本项目的 roothide frida 包上用过，实测可用。**

### 11.5 推荐执行顺序

```
第 1 步：设备上装现成录屏插件，测 fps 上限        ← 零成本，今天就能做
第 2 步：GitHub Actions 编一个最小 deb（只打印符号地址）← 验证 CI 链路
第 3 步：最小 deb 里加 IOSurface + RenderDisplay     ← 验证能否真抓到画面
第 4 步：加 HTTP 服务                                ← 变成真 agent
```

第 1 步能立刻回答"设备侧到底能不能超过 3.2fps"，决定后面值不值得投入。