# 影袋网关契约 v1（设计约定，尚未部署）

目的：将不同来源的普通电影搜索、资源提交及进度转换为一个稳定接口。此文不是对现有 OneStrm / Rex 接口可用性的声明。

所有请求 `Authorization: Bearer <本机Keychain令牌>`，响应 JSON UTF-8。GET 只读，只有显式确认的 POST 可以创建任务。部署时建议私网、TLS、单独最小权限 token、输入校验、限速及审计脱敏；不得复用 Emby 管理员 token。

## GET /v1/search?q=星际穿越

直接返回数组：

```json
[{"id":"opaque-provider-resource-id","title":"星际穿越 (2014)","quality":"2160p HDR","size":"18.6 GB","provider":"授权资源源"}]
```

id 必须由服务端生成及验证，不得接受任意 URL 作为可执行下载地址。服务端负责来源白名单与结果去重。当前客户端没有分页，服务端限制最多50条；返回未搜索到结果用空数组。

## GET /v1/tasks

```json
[{"id":"task-001","title":"星际穿越 (2014)","status":"下载中","progress":0.68}]
```

progress 范围0...1，客户端不后台轮询，仅进入进度页或手动刷新时获取。服务端建议限制最多100条。

## POST /v1/tasks

```json
{"resourceId":"opaque-provider-resource-id"}
```

成功 200/201 返回单个任务，格式与 tasks 一致。服务端必须进行资源授权验证、基于用户+资源的幂等去重；客户端不会自动重试 POST。网络中断时客户端无法判断任务是否已创建，应先刷新任务列表，不要盲目重复提交。暂不允许通过客户端传任意 shell、文件路径、磁力正文、回调地址或外部 URL。

失败 401/403/404/429/5xx。客户端只展示状态码对应的友好提示，不打印可能包含凭据的原始响应体。

## Emby（独立直连，只读）

`GET {embyURL}/Users/{embyUserID}/Items?SearchTerm=...&Recursive=true&IncludeItemTypes=Movie,Series&Fields=OriginalTitle&Limit=100`

请求头 `X-Emby-Token`。读取 `Items[].Name/OriginalTitle`，严格比较去首尾空格、不区分大小写/变音符的名称。此为轻量检查，不能代替 TMDB ID 去重，不可据 false 自动触发下载。

## 未接通时的行为

默认演示模式，搜索结果和任务带演示标记；调用演示提交明确拒绝，不伪造“提交成功”。真实模式缺地址/用户ID/token立即报错；404说明不是兼容网关，不做静默成功降级。
