# Codex Usage Tray

一个 Windows 托盘小工具，用来显示 Codex Desktop 的 token 累计用量和按人民币估算的消耗金额。

它会读取本机 Codex Desktop 的本地数据库，不上传任何数据，也不需要 OpenAI API Key。

## 功能

- 在 Windows 系统托盘显示 Codex 用量图标。
- 鼠标悬停图标可查看简短摘要。
- 双击托盘图标可查看详细用量。
- 右键菜单支持刷新、查看详情、打开配置和退出。
- Token 展示默认使用 Codex 当前线程累计口径，和 ccswitch 这类工具的千万级 `K` 显示更接近。
- 金额估算使用 completion usage 明细，区分普通 input、cached input、output 和 reasoning tokens。

## 显示口径

本工具同时读取两类数据：

1. `state_5.sqlite -> threads.tokens_used`
   - 用于托盘图标显示的 token 数。
   - 这是 Codex 线程级累计/上下文压力口径。
   - 长会话会快速累计到数百万或上千万 token。

2. `logs_2.sqlite -> response.completed`
   - 用于估算费用。
   - 包含 `input_token_count`、`cached_token_count`、`output_token_count`、`reasoning_token_count`。
   - 日志里同一次 completion 可能同时写入 `log_only` 和 `trace_safe`，工具会自动去重。

因此，图标上的 token 数和估算费用不是用同一个原始字段计算的：token 显示更接近 ccswitch 的累计口径，金额估算更接近真实 API usage 口径。

## 系统要求

- Windows 10/11
- PowerShell 5+
- Python 3
- 已安装并使用过 Codex Desktop

默认读取路径：

```text
%USERPROFILE%\.codex\logs_2.sqlite
%USERPROFILE%\.codex\state_5.sqlite
```

## 启动

在项目目录执行：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\Run-CodexUsageTray.ps1
```

或者右键 `Run-CodexUsageTray.ps1`，选择使用 PowerShell 运行。

启动后会在系统托盘出现一个圆形图标。右键图标可以操作。

## 配置

编辑 `config.json`：

```json
{
  "codexLogPath": "%USERPROFILE%\\.codex\\logs_2.sqlite",
  "refreshSeconds": 30,
  "usdToCny": 7.25,
  "tokenDisplaySource": "latestThreadState"
}
```

`tokenDisplaySource` 可选值：

- `latestThreadState`：显示最近更新线程的累计 token，默认值。
- `allThreadState`：显示所有线程的累计 token。
- `completionUsage`：显示从 `response.completed` 去重后的 completion token。

`pricePerMillionUsd` 中可以调整模型价格。当前默认价格只是估算配置，并不代表账单。

## 费用估算

估算公式：

```text
USD =
  non_cached_input_tokens * input_price
  + cached_input_tokens * cached_input_price
  + (output_tokens + reasoning_tokens) * output_price
```

然后乘以 `usdToCny` 得到人民币估算值。

注意：如果你使用的是 ChatGPT/Codex 订阅计划，这个金额不等于真实账单，只是用 API 价格风格做的参考估算。

## 常见问题

### 为什么 token 数会显示 10,000K 以上？

这是线程级累计口径。Codex 长会话中每一轮都会带上大量上下文，`threads.tokens_used` 会按轮累计，所以数字可能远高于单次 API response 的 usage。

### 为什么和 response.completed 的 token 数不同？

`response.completed` 是每次模型完成响应的 usage 明细，适合估算费用；`threads.tokens_used` 是 Codex 本地线程状态累计，适合看当前会话消耗压力。

### 为什么不直接嵌入 Windows 11 任务栏？

Windows 11 24H2 的任务栏不再支持传统 DeskBand/Toolbar 扩展。托盘图标方案更稳定，也不需要修改 Explorer。

## 隐私

工具只读取本机 Codex Desktop 的 SQLite 数据库，并在本机计算显示。不会联网，不会上传日志、账号或 token 数据。

