# StandChillow F1 — iOS dylib 诊断版

## 这是什么
第一个可编译版本，只做探测，**不修改任何游戏内存**：
- 浮动按钮 `F1`（屏幕左侧，红色圆点）
- 点开面板，五个按钮：扫符号 / domain_get / 列 assemblies / 清空 / 关闭
- 用来确认签名后的包里 il2cpp 符号到底能不能拿到

## 编译
推送到 GitHub，Actions 自动跑（macos-14 + Xcode），产物在 Artifacts → `StandChillowF1-dylib`。

本地编译（有 Mac 时）：
```bash
./build.sh
```

## 安装
1. 下载 `StandChillowF1.dylib`
2. 用你的签名工具注入 `Payload/StandChillow.app/Frameworks/UnityFramework.framework/`
3. 重签名 IPA 并安装
4. 进游戏，点左侧 `F1` 按钮

## 反馈
点开面板后依次点「扫符号」→ 截图发回。
需要的信息：
- `il2cpp_domain_get` 的 global / unity 两列是否为 0
- `scan 'mscorlib'` / `scan 'PlayerController'` 是否为 0

判定：
- 有非 0 → 符号可用，走 il2cpp API 路线
- 全 0 → 走静态结构扫描路线（扫 CodeRegistration）
