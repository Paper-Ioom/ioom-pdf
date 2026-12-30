# 扫描表单、论文结果表和多页解析

2026-12-30 · macOS arm64 · 本地 Release 构建

后续的[复杂扫描表格与数值复核](scan-numeric-optimization.md)沿用这里的输入和性能测试方法，补充了稀疏数值、空白保留和多面板结构的核对。

对照为[前一轮开发版](complex-table-optimization.md)。当前环境的 Vision 无法分配 IOSurface，端到端扫描测试走本机英文 Tesseract 5.5.3。以下数字只代表列出的文件和配置。两组表格样本都用于定位和修复问题，不能外推到所有论文或中文扫描件。

## ODL 扫描表格

使用同一版 ODL-Bench 的 42 个含表页面和 55 个表格标注。将原生 PDF 灰度栅格化并移除文字层。表框按 IoU ≥ 0.5 做一对一匹配。行数、列数、各单元格的跨行跨列和占位都正确才算结构匹配。所有非空格采用 NFKC 和空白归一化后精确匹配，保留标点、大小写和负号。结构出错时整张表的单元格得零。

| 输入 → OCR | 结构正确，上轮 → 本轮 | 全部 1,652 个参考非空格中匹配的数量 | 本轮新增正确结构中的精确格数 |
| --- | ---: | ---: | ---: |
| 144 → 216 dpi | 38 → 54 | 1,207 → 1,483 | 276/300 |
| 216 → 216 dpi | 40 → 54 | 1,362 → 1,545 | 183/200 |
| 300 → 300 dpi | 39 → 54 | 1,352 → 1,558 | 206/220 |

三档均定位 55/55 张，跨行结构 6/6，结构正确的表中 94 个参考空白格都保持为空。上轮结构正确的表没有一张退化，原先逐格命中数全部保留。216 dpi 另外跑了 158 个未标表页，误报 0 页。整体 200 页没有 OCR 失败。第 197 页首表原图是单列标题和十条记录，参考为一行两列。引擎保留 11 行 1 列，评分按原参考计错。强制将识别也降到 144 dpi 的额外排查中，第 200 页仍会漏检。

## 论文表格复测

另取 Attention Is All You Need、BERT、Mask R-CNN 和 scikit-learn 的 13 页，按 216 dpi 生成图片 PDF。根据原图单独标出 18 个表号，行数包含逻辑表头和分组行。BERT 表 5 的指标行与折行标签有歧义，Mask R-CNN 表 2 含五个独立子表，两者不计入尺寸。Attention 表 3 和 BERT 表 7 的分组跨度有歧义，仅检查行列数。题注按页号和表号匹配，与 ODL 的定位分数口径不同。

| 指标 | 上轮 | 本轮 |
| --- | ---: | ---: |
| 匹配表号 | 18/18 | 18/18 |
| 有结构化输出 | 3/18 | 14/18 |
| 可判定的行列数正确 | 2/16 | 13/16 |
| 行列及全部合并关系正确 | 2/14 | 12/14 |

根据原图另外抄录 BERT 表 6、8 的全部数据和 Mask R-CNN 表 4、6 的数值列，共 108 个数值。本轮依次为 41/42、36/36、20/20、10/10。BERT 表 6 第一条记录的 MNLI-m 从 77.9 误读为 71.9。上轮四张表均缺少结构，按规则计零。这次抽查不覆盖其他表或方法名。Attention 的三张表和 Mask R-CNN 的多子表仍保留区域，复杂度公式、科学计数法和稀疏分组是后续重点。

## 识别策略与边界

- 先用完整网格和重复对齐的数值行。题注附近的部分横线、分隔竖线及深底表头帮助定位窄表。首列或反白短标签缺字时，只对原图上有依据的小块复读。
- 浅色表单使用横线上下的局部灰度差，对候选区域投影竖线。检查外框在空白带两侧是否连续，从而区分空白行和上下两张表。先确认完整表单，再检查短表，防止把其中两行先拿走。
- 练习表仅在 OCR 文本附近找线，最多检查 32 个候选。重复表头只用于识别字段分组，各列坐标按当前表重新测量。连续数值记录里反复出现带问号的残缺数字时，最多重读一个有题注的区域，上限为 100 万像素和页面的四分之一。
- 已定位的论文结果表会在表框内单独聚类数值中心，避免相邻正文参与行列推断。横线、列中心和标题位置共同决定跨列。零散数字、图例和无法稳定分列的面板保留图片区域。

## 解析开销

只在 Vision 失败且已配置英文后备识别时使用 Tesseract。多页 CLI 可按扫描并发额度借用同一文档内的识别器，识别完成即归还。每次使用前清除自适应状态、重设分段方式和字符白名单，识别后释放图像与结果。直接传入灰度图及跨行字节数，避免为每次局部复读生成 PGM 和新进程。仅接受已知 Homebrew 路径及同一安装目录内的 Tesseract 5 动态库。自定义路径、指定 TESSDATA_PREFIX、加载失败或指定 `--isolate-ocr` 时使用原有子进程。Swift 库默认保持进程隔离，设置 `ParseOptions.reuseTesseract = true` 可启用复用。

对 42 个含表页和 6 个无表页分成 6 份多页 PDF。每份文件启动一个 Release 进程，指定 `--jobs 1`，开启页面 OCR，关闭 LaTeX。每份文件交替运行两个版本，两轮交换先后顺序。计时包含启动、解析与写出 JSON。CPU 和 RSS 由 wait4 记录。每轮时间求和，RSS 取该轮最大值，再对两轮取中位数。

| 48 页，6 份 PDF | 上轮 | 本轮 | 变化 |
| --- | ---: | ---: | ---: |
| 墙钟时间 | 60.77 s | 49.50 s | −18.5% |
| CPU 时间 | 56.71 s | 48.69 s | −14.1% |
| 峰值 RSS | 76.69 MiB | 118.77 MiB | +42.08 MiB |

两轮整组耗时为 59.97 → 49.19 s 和 61.57 → 49.82 s。复用将语言模型和部分原来在子进程里的图像缓冲移入 CLI，主进程需要更多常驻内存。RSS 不是整棵进程树同一时刻的内存之和，不能据此确定整机内存变化。单页 PDF 仍走独立进程。自动调度下，模型数量受实际同时扫描的页数限制。嵌入端或对主进程内存敏感的调用方可以保留进程隔离。

在同一个新构建上另取 dense 和 sparse 两份文件共 12 页，仅切换 `--isolate-ocr`。交替两轮，单路独立进程 → 单路复用的时间中位数为 14.12 → 11.10 s，下降 21.4%。CPU 时间为 13.07 → 11.09 s，主进程峰值 RSS 为 74.80 → 126.24 MiB。各轮导出逐字节相同。此子集用于核对复用效果，不能和整组节省时间相加。

另用 13 页论文扫描件单独测量图表定位所需的低分辨率位图构建。使用 Debug 模块，预先准备引擎已经持有的 216 dpi 灰度图。每页两种路径各预热一次并交替测量八次，取每页中位数再取 13 页中位数。重新绘制 PDF 为 12.73 ms，缩小原始灰度图为 0.79 ms。该结果只覆盖位图构建，不代表整页加速比。

## 回归检查

通过 249 项 Swift 测试和 111 项 Python 测试。

- 6 份共 48 页的文件在单路复用、三路复用、单路独立进程下 JSON 逐字节相同。
- 18 份合成倾斜、模糊、弱对比度及复合失真测试全部通过，360/360 格精确匹配，旋转后中心坐标最大单轴偏差 0.418 pt。
- 原生 PDF 关闭 OCR 后，42 份 Markdown 与 62 张 PNG 的内容均保持一致。扫描页的图表定位改用未经纠偏、去线的原始灰度图，预览导出仍使用源文件。
- 89 份公式扫描件中 84 份 JSON 完全一致。另 5 份中，4 份图表或算法边界变化约 1 pt，另 1 份将原先分散的段落识别为一个算法块，后续公式块索引随之改变。全部公式内容、编号及来源框均保持一致。418 个公式通过渲染，5 个保留原图，渲染错误为零。

## 复现

在仓库根目录执行。BEFORE 和 AFTER 指向两个 Release 可执行文件。生成图片 PDF 需要 pypdfium2 和 Pillow。论文文件名和 SHA-256 见 tools/check_scanned_results.py。使用新的输出目录，避免复用旧数据。

```sh
PY=.build/math-ocr/venv/bin/python
OUT=.build/regression-20261230
ODL=.build/odl-corpus/upstream
mkdir -p "$OUT"/{tables,results,isolated,parallel}
"$PY" tools/check_scanned_tables.py "$OUT/pages" --generate "$ODL" --include-negatives
"$PY" tools/check_scanned_results.py "$OUT/papers" --generate .build/paper-corpus
for src in "$OUT"/pages/*.pdf; do
    "$AFTER" "$src" --jobs 1 -o "$OUT/tables/$(basename "$src" .pdf).json"
done
for src in "$OUT"/papers/*.pdf; do
    "$AFTER" "$src" --jobs 1 -o "$OUT/results/$(basename "$src" .pdf).json"
done
"$PY" tools/check_scanned_tables.py "$OUT/tables" --check "$ODL" --include-negatives --details
"$PY" tools/check_scanned_results.py "$OUT/results" --check --details
"$PY" tools/check_table_degradation.py "$AFTER"
"$PY" tools/check_scan_sessions.py "$OUT/batches" --generate "$OUT/pages"
"$PY" tools/benchmark_equations.py "$BEFORE" "$AFTER" "$OUT"/batches/*.pdf --mode ocr --repeat 2 --out "$OUT/timing"
for src in "$OUT"/batches/*.pdf; do
    name=$(basename "$src" .pdf)
    "$AFTER" "$src" --jobs 1 --isolate-ocr -o "$OUT/isolated/$name.json"
    "$AFTER" "$src" --jobs 3 -o "$OUT/parallel/$name.json"
done
"$PY" tools/check_scan_sessions.py "$OUT/timing/after" --check "$OUT/isolated" "$OUT/parallel"
```
