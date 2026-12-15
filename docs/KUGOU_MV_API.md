# 酷狗 MV 直链（逆向记录）

记录忆光下载酷狗 MV 时实际调用的公开网页接口。结论来自浏览器观察真实播放页 + 阅读页面脚本，
每条都在本机复现过（HTTP 状态码与文件头可验证）。

## 调用链

```
搜索 MV      GET  https://mobiles.kugou.com/api/v3/search/mv?keyword=<kw>&page=1&pagesize=5&format=json
MV 详情      GET  https://mobiles.kugou.com/api/v3/mv/detail?mvhash=<hash>&format=json
MV 页面      GET  https://www.kugou.com/mv/<video_id>.html        → 取出 encode_mvid
播放信息     GET  https://wwwapi.kugou.com/play/mv?...&id=<encode_mvid>&signature=<sig>
下载         GET  data.play[<h264_hash>].downurl
```

搜索返回 `hash`（不是数字 id），详情返回 `video_id`（数字），播放接口只认
`encode_mvid`（6～7 位小写字母数字，形如 `covb0a`），只能从 MV 页面里取。

## 签名

网页端用 `infSign`，算法是：

```
signature = md5(secret + 按参数名排序后 "k=v" 直接拼接（无分隔符） + secret)
secret    = NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt
```

固定参数：`srcappid=2919`、`appid=1014`、`clientver=1000`、`clienttime`/`mid`/`uuid`
都取当前毫秒时间戳、`dfid=-`。参数全集（含 `id`）一起参与签名。

用真实抓包样本反推验证过：`id=covb0a` 那次的真实签名
`d5ad5136dd27ae0149f0d784fe6401ad` 与上式完全一致，因此不是随机盐。

## 清晰度

`data.info.h264` 给出五档 hash，实测分辨率如下：

| 代号 | 分辨率 | 码率（示例） |
|---|---|---|
| `fhd` | 1920×1080 | 4.1 Mbps |
| `hd` | 1280×720 | 2.1 Mbps |
| `qhd` | 960×540 | 1.1 Mbps |
| `sd` | 768×432 | 636 kbps |
| `ld` | 480×270 | 536 kbps |

`data.play[<hash>]` 给出 `downurl` 与 `backupdownurl`，直链回 `mvwebfs.kugou.com`，
带 `Range` 请求返回 `206` + `video/mp4`；主地址失败时改用 `backupdownurl`。

接口主机用 `mobiles.kugou.com`（HTTPS 证书正常），不要用 `mobilecdn.kugou.com`：
后者只有 HTTP 且证书域名不匹配，在 Android 9+ 会被明文流量策略拦掉。
`wwwapi.kugou.com/play/mv` 与 MV 页面本身也都是 HTTPS。忆光的规则是优先 1080p/720p，
只有确实没有更高档时才降级，并在回复里说明。

## 已失效的旧接口

- `trackermv.kugou.com/interface/index.php?cmd=100&hash=..&key=md5(hash+"kugoumvcloud")`
  已整体 404（主机还在，路径没了），网上流传的这套签名不能再用。
- `mobilecdn.kugou.com/api/v3/mv/detail` 必须用 `mvhash=` 参数，用 `hash=`/`id=` 会返回“参数不合法”。

## 边界

- 搜不到同名同歌手的 MV 时不做降级（不拿翻唱或访谈充数）。
- 只用于网页播放器可见的 MV；需要登录或付费的内容不做绕过。