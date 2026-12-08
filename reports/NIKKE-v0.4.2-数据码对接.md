# NIKKE Collector v0.4.2 数据码对接

采集器识别装备词条时复用 `src/data-code/dictionary-v1.json` 的词条档位表。已确认词条类型后，唯一符合该类型档位的百分比可采用，多个合法候选交由后续画面补读。OCR 输出 `5.57%` 和 `5.51%` 时，蓄力速度采用 `5.51%`，对应第 13 阶。

角色码 `NK1.` 和资源码 `NKR1.` 的协议和字典均为 v1。组合码 `NKB1.` 的协议为 v1，内含既有角色与资源子帧。现有 robot v1 实现可以继续导入新旧采集器生成的有效数据码，并按既有规则回复 `NK1-ACK`。请用以下用例核对当前实现。

| 用例 | 预期 |
| --- | --- |
| 角色字典 v1 的蓄力速度第 13 阶 | 解码展示 `5.51%` |
| 角色全量 `raw-full-favorite-level-2`、增量 `raw-delta-favorite-level-3` | 依照向量写入角色，按角色帧校验值回复 `NK1-ACK`。原样重发已成功的最后一批应返回同一条 ACK。 |
| 资源 `all-box-kinds` 及 `unknown-and-zero-amounts` | 材料、产出和箱子匹配向量，保留未知数量与零的区别。 |
| `Test-NikkeDataCode.ps1` 的 `NKB1.` 组合码用例 | 同批写入角色与资源，ACK 使用角色子帧的校验值。 |

[角色向量](test/nikke-data-code-v1-vectors.json) · [资源向量](test/nikke-resource-code-v1-vectors.json) · [编解码与回执回归脚本](test/Test-NikkeDataCode.ps1)
