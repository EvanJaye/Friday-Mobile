# Friday Mobile

用 Xcode 打开 FridayMobile.xcodeproj，选择 FridayMobile Scheme。应用使用 SwiftUI 和本地 FridayCore 包，最低 iOS 17。真机运行需选择开发团队签名。工程已生成，修改 project.yml 后可用 xcodegen generate 重新生成。

在手机上点「添加电脑」，扫描移动端插件的 v2 二维码，或粘贴配对链接。核对实例和地址后确认配对。局域网联调请选择中转服务地址并允许访问本地网络。支持 HTTPS 和私有 IPv4 或 .local 的 HTTP 地址，每台电脑保存一条所选线路。设备凭据按实例保存在本机解锁后可用的 Keychain，配对票据不落盘。

前台每 30 秒刷新状态，也可以下拉刷新。点击电脑浏览和搜索工作区。左滑移除仅删除本地记录，撤销授权需在电脑插件中进行。

## 离线验证

```sh
swift test
xcodebuild -project FridayMobile.xcodeproj -scheme FridayMobile -destination 'generic/platform=iOS Simulator' -derivedDataPath .build/ios build
```

向量来自 WNLUO/dsh-mobile-plugin 的 test/e2ee-vectors.json（MIT），与 dsh-mobile-client 副本一致。默认跳过真实请求。

## P1 配对联调

先启动 DSH Lab 并确认已连接中转服务。在 Mac 上通过环境变量指定 Lab 目录、中转地址和实例 ID 后执行以下命令，需要 Node.js 和 Lab 的移动插件。

```sh
FRIDAY_P1=1 FRIDAY_LAB_DIR=/path/to/lab FRIDAY_RELAY_URL=http://<relay-host>:18788 FRIDAY_INSTANCE_ID=<instance-id> swift test
```

测试在内存中生成并识别真实配对二维码，经中转服务配对，重读隔离的钥匙串记录并检查在线状态和工作区，撤销测试授权后验证拒绝访问。不发送模型请求。若强行中断，请检查 Lab 的 Friday Mobile 授权。摄像头和 iOS 本地网络权限需真机验证。

## P0 对话联调

仅在 Mac 上运行。先确认 DSH Lab 已连接局域网中转服务，且 Lab 的 OpenViking 自动采集已关闭。测试本身不启动宿主或修改采集设置。Lab.swift 通过环境变量核对实例、地址、隧道校验和默认工作区。从 Lab 本地 relay.json 读取配对票据，不打印密钥。

```sh
FRIDAY_LAB_E2E=1 FRIDAY_LAB_DIR=/path/to/lab FRIDAY_RELAY_URL=http://<relay-host>:18788 FRIDAY_INSTANCE_ID=<instance-id> swift test
```

每次运行会配对新测试设备、创建会话、发送一次真实模型请求并保留记录，可能产生费用。收到 SWIFT_OK 后重新连接并按事件序号回放，核对历史，然后撤销本次凭据。若强行中断，请在 Lab 中检查 FridayCore Lab 设备授权。

## 当前边界

客户端支持 v2 配对、签名请求、列表解包和单行加密 SSE 帧。公开查询参数会出现在 URL 中，仅用于会话 ID 和回放序号等公开字段。尚未开放敏感参数请求，不协商 gzip。尚未实现线路自动切换。局域网 HTTP 中转仅用于开发，iOS App 的网络权限和真机连接需单独验证。

## P2 历史阅读

点工作区进入会话列表，可按标题或最近消息查找。子代理记录会按父会话目录解析。打开会话后在顶部加载更早消息，右上角返回最新一条。每次请求 40 个事件，宿主折叠后的消息数可能不同。代码块支持横向滚动和复制。使用原生行内 Markdown 和常见块级格式，语法着色基于通用词法规则。

保持 Lab 在线，在有长会话的默认工作区运行以下只读历史联调。它沿用 P1 的临时配对与撤销流程，不会发送聊天消息。

```sh
FRIDAY_P1=1 FRIDAY_P2=1 FRIDAY_LAB_DIR=/path/to/lab FRIDAY_RELAY_URL=http://<relay-host>:18788 FRIDAY_INSTANCE_ID=<instance-id> swift test
```

## P3 实时对话

在工作区的会话列表点右上角新建，或打开已有主会话。连接就绪后可发送文字，生成时点红色停止键。离开会话会关闭手机的订阅，电脑上的任务会继续运行。子代理仍为只读。

审批卡只在对应会话中出现。核对电脑、工具和命令后选择拒绝或允许一次。其他端作答后卡片会关闭。连接恢复时重新拉取历史与待审批项，不自动重发写请求。

在 Mac 上仅针对已关闭共享记忆采集的 DSH Lab 执行 `FRIDAY_P3=1 swift test`。它新建一条会话，验证文本增量和落盘回复，再发起并停止第二轮任务，最后撤销临时配对。两次请求会消耗模型用量。审批事件测试使用固定样例。
