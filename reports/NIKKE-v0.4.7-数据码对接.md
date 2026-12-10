# NIKKE Collector v0.4.7 数据码对接说明

采集器和 robot 同步改用 `NK2.` 角色码及 `NKB2.` 组合码。每个角色码只包含本轮成功采集且通过编码校验的完整记录。取消批次基准、增量标记和 ACK 回执。资源码 `NKR1.` 沿用 v1。

## 版本和启用方式

| 项目 | 前缀 | 协议 | 字典 |
| --- | --- | --- | --- |
| 角色 | `NK2.` | v2 | `src/data-code/dictionary-v1.json` |
| 资源 | `NKR1.` | v1 | `src/data-code/resource-dictionary-v1.json` |
| 组合 | `NKB2.` | v2 | 由两个子帧各自指定 |

清单 `src/data-code/manifest.json` 的 `protocolVersion` 和 `bundleProtocolVersion` 改为 2。`resourceProtocolVersion`、`latestDictionaryVersion`、`latestResourceDictionaryVersion` 均为 1。两个字典文件原样使用，角色通过固定短编号映射到资料库 UUID。

启用新版时，接收 `NK2.`、`NKB2.` 和 `NKR1.`。收到 `NK1.` 或 `NKB1.` 时提示「请升级 NIKKE 采集器并重新生成数据码」，保留已导入的记录。已有角色记录和资源快照可直接供新版继续使用，历史导入序号无需迁移。

## 角色帧

```text
NK2.<Base64url(frame)>
frame   = header || wirePayload || checksum:u32le
header  = flags:u8 || dictionaryVersion:ULEB128
payload = recordCount:ULEB128 || record × recordCount
```

- Base64url 省略转换后的填充等号。ULEB128 使用最短表示。字典版本与角色数量为 1–65535，角色短编号升序排列且每个只出现一次。
- `flags` 最低位表示 raw Deflate，其余位为 0。压缩体严格更短时发送端使用压缩，接收端使用 `zlib.decompress(wirePayload, wbits=-15)` 或等效实现。CRC-32 按原帧头和**解压后**的载荷计算，使用与 `zlib.crc32` 相同的算法，帧尾按无符号 32 位小端读取。
- 单条记录沿用 v1 字节布局。角色短编号 1–254 使用单字节，255–65535 使用 `FF` 后接该编号的 ULEB128。后接两个技能字节（高位到低位分别为星级、技能 1、技能 2、技能 3），一个收藏品字节和两个小端装备字节。
- 收藏品字节的 bit 4–5 为类型，低四位为等级。类型 0 表示未佩戴且等级为 0，1 表示 R，2 表示 SR。R 和 SR 等级均为 0–15。类型 3 表示珍藏品，等级为 1–3。星级范围为 0–10，技能范围为 1–10。
- 装备字按头、身、臂、腿顺序各占三位。0–5 为 T10 等级，7 为非 T10 或空装备位，6 为非法值。bit 12 为词条模式，bit 13–15 为 0。连续模式为每个 T10 部位读取三个槽字节，0 表示空槽。位图模式先读取两字节小端位图（低 12 位按部位和槽位顺序），再按置位顺序读取非空词条字节。词条编号为 `(类型编号 - 1) × 15 + 档位`，范围 1–135。

## 资源和组合码

```text
NKB2.<Base64url(ULEB128(characterFrameLength) || characterFrame || resourceFrame)>
```

角色帧是 `NK2.` 的解码字节，资源帧是 `NKR1.` 的解码字节。长度按字节计，两个子帧各带帧头和 CRC-32，外层无额外 CRC。仅有一项采集成功时就发送该项的前缀。两项都没有成功记录时无需发送。

`NKR1.` 的字典、位图、数值和资源箱布局保持 v1。可沿用 robot 的资源解码器和资源回归向量。[资源 v1 规范](NIKKE-数据码-robot-接入.md#资源数据码-v1) · [资源 v1 测试向量](test/nikke-resource-code-v1-vectors.json)

## robot 导入

1. 使用消息发送者的 QQ 身份查找绑定，沿用该身份的权限检查。复用 v1 的角色记录解析，更新 v2 帧头和组合码分发。
2. 校验前缀、字典、长度、压缩、CRC、记录字段及帧边界后，按绑定和 UUID 批量合并本轮的角色。未出现在码里的角色保留原数据。组合码两个子帧都通过校验后在同一次操作写入，任一校验失败保留原状态。
3. 返回普通导入结果，例如「已更新 1 名妮姬」。重复导入相同码应得到相同的账户数据。从 QQ A1 导入到 QQ A2 的任何先后顺序均不依赖导入次数。
4. 同一台电脑的重采勾选是本地提示。切换账号时在「选择妮姬」清空原名单后重新选人，重采弹窗里取消希望重新采集的勾选。采集器本地提示无需 robot 提供状态。

## 回归用例

| 数据码或场景 | 预期 |
| --- | --- |
| `NK2.AAEBAQEjAP8PogX0yw` | 字典 v1，编号 1，星级 0、技能 1/2/3、无收藏品、无 T10。完整帧字节 `00 01 01 01 01 23 00 FF 0F A2 05 F4 CB`。 |
| `NK2.AQEdxMkNgCAAADDxAEEFZAX3n1GS9tERwrf8bfXm3Yejk09nF1--_bi6ufv18ASFLKSP` | raw Deflate，解压后读到顺序编号 1–18，均为星级 0、技能 1/2/3、无收藏品、无 T10。 |
| `NKR1.AAEBxgQAgMBQxQ` | 只包含同步器 582，其他资源字段未知，资源箱为空。 |
| `NKB2.DQABAQEBIwD_D6IF9MsAAQHGBACAwFDF` | 上述单角色和资源子帧一起通过校验并保存，角色子帧长度为 13 字节。 |
| 连续代采两个账号，第二轮只成功采集一个角色 | 第二轮码只含该角色。用 QQ A2 发送时只更新 A2 对应的数据。 |
| 角色部分失败，或双选时资源失败 | 已成功的角色可单独导入，失败角色保留 robot 内原记录。角色全部失败且资源成功时只导入 NKR1。 |
| 破坏任一子帧 CRC、组合长度越界、未知角色编号、附加多余字节 | 拒绝整条消息，保留原数据。 |
| `NK1.` 或 `NKB1.` | 提示升级采集器并重采。 |

[采集器数据码回归脚本](test/Test-NikkeDataCode.ps1)
