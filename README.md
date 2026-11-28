[README.md](https://github.com/user-attachments/files/35555138/README.md)
# GeoBack · IP 归位

> Google「送中」拉回与保养的一键脚本。
> 基于 [alexliyu7352/google_ip](https://github.com/alexliyu7352/google_ip)（ip-reanchor）。

VPS 的 IP 被 Google 判定到中国（俗称「送中」）后，YouTube Premium、Google 搜索等服务会按中国地区处理。
GeoBack 在服务器上自动部署 ip-reanchor：用 IP 实际所在地区的语言、坐标和当地热搜词，持续产生「本地用户」的访问，让 Google 的地区判定慢慢回到正确的地方。拉回来以后，它会自动转为低频保养，防止再被送中。

💬 交流群：<https://t.me/Impart_Chat>

---

## 特性

- **一条命令装好**：自动安装依赖、下载上游项目、检测出口 IP 和地理位置、选择城市、体检、写入定时任务。
- **IPv4 / IPv6 分开处理**：双栈机器的两个出口各自体检、各自养护，互不影响。
- **自动选城市**：按 IP 的地理位置选最近的内置城市；300 km 内没有内置城市时，改用 IP 的经纬度。
- **两种模式，按体检结果自动切换**：被送中的做「治疗」，正常的做「保养」，不看天数，只看结果（见下文）。
- **不跟原有定时任务冲突**：只增删自己的任务，其他 crontab 内容保持不变。
- **一条命令看状态**：当前模式、最近体检记录和日志都能直接看到。

## 一键安装

需要 root 权限：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/Kyoma1013/GeoBack/main/geoback.sh)
```

也可以先下载再运行：

```bash
curl -fsSL https://raw.githubusercontent.com/Kyoma1013/GeoBack/main/geoback.sh -o geoback.sh && bash geoback.sh
```

安装过程分 7 步，最后一步会列出养护计划，确认后才写入定时任务：

```
==> 6/7 体检（Google 跳转 / YouTube Premium / YouTube Music）
  ✔ IPv4: OK（目标 SG 达成；Jump=US Prem=SG Music=SG）
  ✘ IPv6: CN_LOCKED（已被判到中国，送中）

==> 7/7 养护计划
  IPv4  保养  每 6 小时轻量一轮 + 每 24 小时全量一轮，体检一出现送中立刻升级为治疗
  IPv6  治疗  每 20 分钟全量一轮，直到连续 3 次体检 OK 再降为保养
  按以上计划写入定时任务？ [Y/n]
```

## 两种模式

```
          任意一次体检出现 CN_LOCKED / DRIFT
   保养 ─────────────────────────────────────▶ 治疗
    ▲                                           │
    └──────── 连续 3 次体检都是 OK ◀────────────┘
```

| 模式 | 什么时候用 | 运行频率 |
|---|---|---|
| **治疗** | 被送中（`CN_LOCKED`），或被判到别的地区（`DRIFT`） | 每 20 分钟全量一轮：5–8 个动作，每轮结束时体检 |
| **保养** | 体检正常（`OK`） | 每 6 小时轻量一轮（2 个动作 + 体检），每 24 小时全量一轮，其余时间不发请求 |

- **保养 → 治疗**：只要有一次体检出现 `CN_LOCKED` 或 `DRIFT`，立刻升级。
- **治疗 → 保养**：连续 3 次体检都是 `OK`（大约 1 小时），判定为已恢复，降为保养。只看 1 次的话，偶然的误报会让模式来回切换。
- **体检失败**（`PROBE_FAIL`，一般是网络问题）不计入：既不触发升级，也不打断连续 OK 的计数。

体检看三项：google.com 的跳转、YouTube Premium 的地区、YouTube Music 的地区。

## 常用命令

安装完成后，脚本会复制一份到 `/root/google_ip/geoback.sh`，以后都用这份：

```bash
bash /root/google_ip/geoback.sh status            # 查看模式、最近体检记录和日志
bash /root/google_ip/geoback.sh --update          # 更新 GeoBack 和上游代码（保留数据）
bash /root/google_ip/geoback.sh uninstall         # 删除定时任务
bash /root/google_ip/geoback.sh uninstall --purge # 删除定时任务、程序和全部数据
```

`status` 的输出示例：

```
==> 定时任务与模式
  IPv4  保养  最近体检 OK；上次全量 11-28 18:10 UTC，上次轻量 11-29 00:10 UTC
  IPv6  治疗  每 20 分钟全量；最近体检 CN_LOCKED，已连续 OK 0/3 次（满了降为保养）
```

## 选项

| 选项 | 说明 |
|---|---|
| `--region CODE` | 手动指定城市代码，例如 `TW-Taipei`、`US-Los_Angeles`、`SG-Singapore`。不指定时按 IP 位置自动选择 |
| `--family 4\|6\|both` | 只处理指定的协议族。默认本机有哪个就处理哪个 |
| `--dir PATH` | 安装目录，默认 `/root/google_ip` |
| `--update` | 下载最新的 GeoBack 和上游代码 |
| `-y`, `--yes` | 跳过确认，全部按默认处理 |
| `--purge` | 和 `uninstall` 一起用，同时删除程序和数据 |

带参数的一键安装：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/Kyoma1013/GeoBack/main/geoback.sh) --region TW-Taipei -y
```

查看所有内置城市：

```bash
cd /root/google_ip && ~/.local/bin/uv run python reanchor.py regions
```

## 系统要求

- **主要支持**：Debian 12 (bookworm)、Debian 13 (trixie)
- **也兼容**：Ubuntu、CentOS 7+、Rocky、Alma
- 需要 root 权限，并且能访问 GitHub 和 Google
- Python 3.10+：系统自带的版本够用就直接用；不够时 uv 会自动下载一个

## 资源占用（估算）

| | 治疗期间 | 保养期间 |
|---|---|---|
| CPU | 几乎为 0 | 几乎为 0 |
| 内存 | 每轮约 50–80 MB | 每 6 小时才运行一次 |
| 流量 | 约 200–400 MB/天 | 约 20–30 MB/天 |
| 磁盘 | 约 70 MB，另外下载 Python 时再多约 100 MB | 同左 |

512 MB 内存的机器就能跑。如果服务器按流量计费，要留意治疗期间的流量；恢复后会自动降到保养，流量就很小了。

## 文件位置

| 路径 | 内容 |
|---|---|
| `/root/google_ip/` | 上游程序和 `geoback.sh` |
| `~/.ip-reanchor/reanchor.log` | 运行日志，模式切换记为 `[geoback-v4]` / `[geoback-v6]` |
| `~/.ip-reanchor/probe_history.jsonl` | 每次体检的记录 |
| `~/.ip-reanchor/geoback_mode_v4` / `_v6` | 当前模式（`treat` 或 `maint`） |
| `~/.ip-reanchor/cookies_*.json` | 每个 IP 的 Cookie，让每轮运行保持同一个身份 |

## ⚠️ 注意事项

1. **同时提交 Google 官方更正表单。** 确认被送中后，到 [Report IP problems](https://support.google.com/websearch/workflow/9308722) 提交 IP 和它实际所在的国家。Google 处理得很慢，也不会回复，和脚本同时进行，哪个先生效都行。
2. **拉回之前，别让人在国内的手机用这个 IP 做代理出口。** 安卓的 Google 服务会上报真实位置，可能不经过代理，脚本的效果抵不过它。
3. **整个网段都被送中的，基本拉不回来。** 同一网段里如果有大量中文用户，脚本产生的那点流量会被淹没。IPv6 常常按整段判定，这种情况更常见。跑了 1–2 周仍然是 `CN_LOCKED`，就考虑换 IP，或者让 Google 相关流量只走 IPv4。
4. **要看长期效果。** 治疗通常要几天到几周，不要只看一天的结果。恢复后保养任务也不要删，停掉以后可能慢慢又被判回中国。
5. **风险自担。** 本工具会自动产生访问 Google 的模拟流量，可能违反 Google 的服务条款。效果因网段和使用情况而异，无法保证一定成功。

## 常见问题

**运行时卡住不动？**
在 7/7 步会等待确认，直接按回车就是同意。用 `-y` 可以跳过确认。

**提示 `$'\r': command not found`？**
脚本被保存成了 Windows 换行（CRLF）。直接用上面的 curl 命令下载就不会有这个问题。

**怎么换城市？**
加上 `--region 城市代码` 重新运行一次安装，旧的定时任务会自动被替换。

**以前手动加过 `reanchor.py run` 的定时任务？**
重新运行安装就行，旧任务会被自动识别并替换，不会重复运行。

## 致谢与许可

- 拉回逻辑来自 [alexliyu7352/google_ip](https://github.com/alexliyu7352/google_ip)（ip-reanchor）。安装时 GeoBack 从上游仓库下载这个程序，没有修改它的逻辑，只把中文地图搜索词改成了繁体。
- 上游的区域数据和种子词库来自 [hotyue/IP-Sentinel](https://github.com/hotyue/IP-Sentinel)（AGPL-3.0）。
- 交流群：<https://t.me/Impart_Chat>
