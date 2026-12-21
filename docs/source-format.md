# RoyM音乐音源配置格式（schemaVersion 1）

RoyM音乐的 JSON 音源是一份自包含配置：它描述音乐 API 的若干条线路、支持的音质，以及搜索 / 播放 / 歌词接口如何请求、如何从响应中取字段。JSON 音源的线上接口完全由使用者自行添加。

> 本文档只描述 JSON 音源。洛雪 JS 自定义源（`.js`）使用另一套协议，请使用「音源 → 洛雪 JS 音源」入口，并参考 README 的「洛雪 JS 自定义源」章节。v1.2.0 为了支持这类脚本，应用内置了面向酷我、酷狗、QQ音乐、网易云音乐和咪咕音乐的搜索适配。

> 应用内「音源 → JSON 音源格式与自动选路说明」提供了相同内容，并附带可一键复制的示例。

## 最小示例

```json
{
  "schemaVersion": 1,
  "id": "my-music-api",
  "name": "我的音乐 API",
  "version": "1.0.0",
  "author": "me",
  "description": "可选描述",
  "icon": "waveform",
  "tintHex": "#FF6B8B",
  "qualities": ["128k", "320k", "flac"],
  "headers": { "Accept": "application/json" },
  "mirrors": [
    { "name": "主线路", "baseURL": "https://music.example.com" },
    { "name": "备用线路", "baseURL": "https://mirror.example.com" }
  ],
  "endpoints": {
    "health": { "method": "GET", "path": "/health" },
    "search": {
      "method": "GET",
      "path": "/api/search",
      "query": { "q": "{query}", "limit": "{limit}" },
      "itemsPath": "data.items",
      "fields": {
        "id": "id",
        "title": "title",
        "artist": "artist",
        "album": "album",
        "cover": "cover",
        "duration": "duration",
        "durationUnit": "seconds"
      }
    },
    "stream": {
      "method": "GET",
      "path": "/api/stream/{id}",
      "query": { "quality": "{quality}" },
      "urlPath": "data.url"
    },
    "lyric": {
      "method": "GET",
      "path": "/api/lyric/{id}",
      "lyricPath": "data.lyric",
      "translationPath": "data.translation"
    }
  }
}
```

## 顶层字段

| 字段 | 必填 | 说明 |
| --- | --- | --- |
| `schemaVersion` | 否 | 当前固定为 `1`（缺省为 1） |
| `id` | 是 | 小写字母、数字、点、下划线、连字符；需唯一，`demo` 为内置保留 |
| `name` | 是 | 展示名称，40 字符以内 |
| `version` | 否 | 默认 `1.0.0` |
| `author` | 否 | 作者 |
| `description` | 否 | 展示描述 |
| `homepage` | 否 | 音源主页；`http/https` 地址会显示为可点击链接 |
| `icon` | 否 | SF Symbol 名称，默认 `waveform`；无效名称回退为 `waveform` |
| `tintHex` | 否 | 卡片强调色，如 `#FF7A59` |
| `qualities` | 是 | `128k` / `320k` / `flac` / `flac24bit` 的非空子集 |
| `headers` | 否 | 所有接口共用的请求头，值支持占位符 |
| `mirrors` | 是 | 至少一条，且至少一条处于启用状态 |
| `endpoints` | 是 | 包含必填的 `search` 与 `stream`，可选 `health` 与 `lyric` |

### mirrors

```json
{ "name": "主线路", "baseURL": "https://music.example.com", "enabled": true }
```

- `baseURL` 仅支持 `http/https`，末尾斜杠会自动去掉。
- 应用会按自动选路结果重排线路；用户也可在音源详情中关闭自动选路并手动指定优先线路。
- 所有线路共享同一套接口模板。

## 接口模板

`search`、`stream`、`lyric`、`health` 之间有一些公共字段：

| 字段 | 说明 |
| --- | --- |
| `method` | 默认 `GET`；可设为 `POST` 等 |
| `path` | 相对线路 `baseURL` 的路径，或完整的 `http/https` 地址 |
| `query` | 查询参数键值；值支持占位符 |
| `headers` | 仅该接口使用的额外请求头 |
| `body` | 请求体模板（通常配合 `POST`），支持占位符并按 JSON 字符串规则转义 |

### 占位符

| 占位符 | 出现位置 | 含义 |
| --- | --- | --- |
| `{query}` | search | 搜索关键词 |
| `{limit}` | search | 本次搜索的最大数量 |
| `{page}` | search | 页码，当前固定为 `1` |
| `{id}` | stream / lyric | 歌曲远端 id（来自搜索的 `fields.id`） |
| `{quality}` | stream | `128k` / `320k` / `flac` / `flac24bit` |
| `{title}` / `{artist}` | stream / lyric | 歌曲名与歌手名 |

`path` 与 `query` 中的值会自动进行 URL 编码；`body` 中的值会按 JSON 字符串转义。

### search

| 字段 | 必填 | 说明 |
| --- | --- | --- |
| `itemsPath` | 是 | 指向歌曲数组的点路径；接口直接返回数组时填根路径（空字符串） |
| `fields.id/title/artist` | 是 | 字段映射 |
| `fields.album/cover/duration` | 否 | 字段映射 |
| `fields.durationUnit` | 否 | `seconds`（默认）或 `milliseconds` |

字段映射使用点路径，支持数组下标：`data.items`、`artist.name`、`artists.0.name`。数组型歌手字段会用 `, ` 连接。

搜索响应示例：

```json
{
  "data": {
    "items": [
      {
        "id": "1001",
        "title": "凌晨四点的海",
        "artist": "林间电波",
        "album": "潮汐来信",
        "cover": "/covers/1001.jpg",
        "duration": 214
      }
    ]
  }
}
```

封面相对地址会以发起请求的线路 `baseURL` 为基准解析；以 `//` 开头的地址会补上 `https:`。

### stream

| 字段 | 必填 | 说明 |
| --- | --- | --- |
| `urlPath` | 否 | 默认 `data.url`；留空表示接口直接返回纯文本音频 URL |

```json
{ "data": { "url": "https://cdn.example.com/1001.mp3" } }
```

返回的 URL 可以是绝对地址，也可是相对线路的地址；最终只接受 `http/https` 地址。

### lyric

| 字段 | 必填 | 说明 |
| --- | --- | --- |
| `lyricPath` | 否 | 默认 `data.lyric`；留空表示接口直接返回纯文本 LRC |
| `translationPath` | 否 | 指向翻译 LRC 文本 |

```json
{ "data": { "lyric": "[00:01.00]第一句歌词", "translation": null } }
```

应用会解析标准 LRC：多时间戳、`mm:ss.xx` / `mm:ss.xxx`，并把翻译按时间戳附着到原文。逐字歌词标签（如 `<0,36>`）会被移除。

### health

不填时，用 `GET /` 判断线路可达性；填了之后用该接口，要求返回 2xx/3xx。`health` 支持普通模板字段（`query` / `headers` 等）。

## 校验规则

- `id` 必须唯一，不能是 `demo`。
- 至少存在一条 `mirrors`，且至少一条 `enabled` 为真；重复的 `baseURL` 会被拒绝。
- `qualities` 至少包含一种音质。
- `search` 的 `id/title/artist` 字段映射不能为空；`search.path` 与 `stream.path` 不能为空。
- 每条线路的 `baseURL` 必须是有效的 `http/https` 地址。
- 编辑已有音源时不能修改 `id`。

保存时只做格式校验，不联网请求；保存后应用会自动对启用的线路测速。

## 自动选路行为

1. **测速**：启动应用、手动点击「重新测速 / 测试全部线路」或保存音源后，对所有启用线路并发探测。记录延迟、成功/失败状态。
2. **线路排序**：自动选路开启时，线路按 `延迟 + 近期连续失败惩罚` 排序；未测速线路使用中等权重；确认不可用的线路排在最后。关闭自动选路时，用户选定的优先线路排第一，其余按配置顺序回退。
3. **单次请求的失败切换**：搜索、播放地址、歌词请求都在当前线路失败后自动尝试下一条线路，并记录失败。
4. **跨音源合并**：搜索时并行请求全部已启用线上音源，按「歌名 + 歌手」（忽略大小写、全半角、空白）合并同一首歌；保留各来源作为备用候选。
5. **播放时**：先按音源优先级尝试所选音质，再尝试更低音质；只提供更高音质的音源会作为最后备选。每条链路最多保留前 5 个候选。若播放地址全部失败，会返回可读的错误信息。
6. **同一首歌的候选**会被收藏、歌单、历史与下载元数据保存，后续播放继续享有备用源。

## 请求超时

| 请求 | 超时 |
| --- | --- |
| 搜索 | 20 秒 |
| 播放地址 | 15 秒 |
| 歌词 | 15 秒 |
| 测速 | 6 秒 |

## 安全与兼容性

- 支持 `http` 与 `https`（应用已为自签名场景放开 ATS）；在公网使用时建议配置 `https`。
- 不执行任何 JavaScript 代码，也不会自动下载或更新第三方配置。
- 歌词/音频 URL 若需要特殊请求头，请把请求头写入 `headers` 或对应接口的 `headers`，应用会把 stream 接口的非内容相关请求头传给播放器；封面图片加载不会携带自定义请求头。
- 应用的源码兼容层与洛雪音乐的 `.js` 自定义源脚本不是同一种格式；本文档描述的是RoyM音乐自己的自包含 JSON 协议。

## 参考服务

仓库的 `server/server.js` 是一个零依赖的参考实现，包含两条延迟不同的线路，并可直接通过 `/source.json` 返回一份可导入的音源配置。详见根目录 README。
