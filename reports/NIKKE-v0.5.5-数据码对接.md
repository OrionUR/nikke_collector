# NIKKE 采集器 v0.5.5 数据码对接说明

请 robot 侧在接收 v0.5.5 数据码前加载角色字典 v2，保留 v1，按每个角色帧指定的字典解码。v0.5.5 生成的角色帧即使只含老角色，也会标记字典 v2。只支持字典 v1 的实现需要更新字典加载逻辑或缓存。

## 版本与兼容性

| 数据 | 前缀 | 协议 | 字典 |
| --- | --- | --- | --- |
| 角色 | `NK2.` | v2 | 新增 `src/data-code/dictionary-v2.json`，继续支持 `dictionary-v1.json` |
| 资源 | `NKR1.` | v1 | `resource-dictionary-v1.json`，无变化 |
| 组合 | `NKB2.` | v2 | 两个子帧分别指定字典 |

`src/data-code/manifest.json` 中只改动 `latestDictionaryVersion`，由 1 升为 2。短编号 1 至 162 和所有词条档位均未改变。字段布局、校验、压缩、按消息发送者绑定及单轮导入规则沿用 [v0.4.7 对接说明](NIKKE-v0.4.7-数据码对接.md)。历史数据无需迁移。

## 角色映射

| 角色 | 短编号 | UUID | 字典 |
| --- | ---: | --- | --- |
| 吉萝婷 | 127 | `b44d3fb7-7af3-4d9d-867d-6c39976a2d0d` | v1、v2 |
| 梅登 | 130 | `bbaac573-b16e-4f34-b26e-f4fba12c4084` | v1、v2 |
| 梅登：冰玫瑰 | 163 | `33b1eefb-251e-4389-9f70-a861c7a1ca4b` | v2 |
| 吉萝婷：寒冬杀手 | 164 | `8e0131fa-3136-47fa-8c6e-3b052e70becc` | v2 |

请按 UUID 确认四条独立记录。新角色沿用 robot 人物目录中的 UUID。避免根据冒号前的名称合并或按当前 UUID 顺序重新编号。读取不到指定字典时，刷新清单及对应文件。仍缺失时提示字典版本不可用，保留已有记录。

## 可直接回放的样例

以下均为合成记录，角色为 0 星、技能 1/2/3，无收藏品、装备等级和词条。组合码中的资源仅含同步器等级 582。

| 数据码 | 预期 |
| --- | --- |
| `NK2.AAEBAQEjAP8PogX0yw` | 字典 v1，编号 1 |
| `NK2.AAIBAQEjAP8PQQJ7RQ` | 字典 v2，同一编号 1 |
| `NK2.AAIBowEjAP8PpLKvEQ` | 字典 v2，仅梅登：冰玫瑰 |
| `NK2.AAIBpAEjAP8PHIKqDA` | 字典 v2，仅吉萝婷：寒冬杀手 |
| `NK2.AQJjqWdUZvjP3wQmF4PJJWASANRJutE` | 压缩帧，编号 127、130、163、164 各一条 |
| `NKB2.FwECY6lnVGb4z98EJheDySVgEgDUSbrRAAEBxgQAgMBQxQ` | 同一组四名角色，附资源码 `NKR1.AAEBxgQAgMBQxQ` |

交替导入前两条，确认编号 1 指向同一 UUID。再导入四人组合码，单独更新一位新角色，确认其原版及另外两名角色的记录保持不变。移除测试缓存中的 v2 字典后重试，确认能重新获取字典或明确报告版本缺失。
