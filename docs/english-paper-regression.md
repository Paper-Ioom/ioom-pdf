# 英文论文解析回归

本轮优先处理有原生文字层的英文论文，保留已有中文能力。没有增加模型或要求全页 OCR。基线是开始本轮工作时的本地 Release 构建，两版使用相同 PDF 和参数。开发样本用于定位问题，单列的 10 份留出文档只在规则确定后用于评估。

## 核心结果

| 对象 | 原表现 | 当前表现 |
| --- | --- | --- |
| Attention 表 3 | 25 行 × 4 列，稀疏行导致列数低估 | 21 行 × 13 列，含一行表头。按位置匹配 95/95 个数字，保留 136/136 处空白 |
| Attention 表 2 和 BERT 表 2、3、6、8 | 表头分组不完整，BERT 表 8 混入前段末尾 | 识别两层或三层表头，保留 NER 的跨列关系，段落末尾回到正文 |
| REVTeX 的 AAPM、APS、AIP、SOR 样例 | 4 份样例均漏掉 B1、B2a、B2b、B2c | 恢复 16/16 个编号，4 组子公式引用分别指向 3 个目标 |
| Adam 第 2、9 页 | 有算法框，没有结构化步骤 | 分别导出 17 行和 15 行，包含输入条件、循环缩进和返回语句 |
| algorithm2e 示例 | 9 页中 0 页有结构化步骤 | 8/9 页导出步骤。7 页的 217 个行号连续，另 1 页无编号。第 6 页混合稀疏行号和注释，仍未恢复 |
| Mask R-CNN 图 3 | 长图注在第 10 行截断，末尾混入正文 | 12 行图注完整，末尾的 [15] 可从图注跳至文献并返回 |
| ACM、PMLR、REVTeX 图像 | 首页图片混入作者栏，多面板图混入段尾，宽图截边 | 检查 4 张首页照片、PMLR 图 4 和 AIP、SOR 两张宽图的边界 |
| PRTEC、ASME、AAPM | 无标点的图号和标题被当成正文 | 3 个开发样例及 AAPM 的 2 张图恢复，ASME 图内两段标注不再单独成式 |

Adam、Attention、BERT、k-FED、FedBAT、Mask R-CNN 共 83 页，117 个行间公式块的位置和编号与基线一致。抽查的 44 个行间和 24 个行内公式均通过原有检查。6 份带 LaTeX 的 JSON 在 `--jobs 1` 和 `--jobs 4` 下逐字节相同。JSON 与 Markdown 共校验 483 处引用、527 条链接及其反向索引。链接数不代表引用召回率。

## 验证边界

- 对 60 份原生 PDF 共 518 页进行版面解析。前 50 份共 443 页，包含 6 篇论文、期刊及会议模板等。PRTEC 与 ASME 样例曾用于定位无标点图注，全部归入开发和探索集。
- 新增的 10 份留出文档共 75 页，含期刊模板、技术报告和排版样例。在 8 个带编号的图例中，按页面匹配 7/8，未出现额外图片块，基线和当前版相同。PracTeX 第 2 页只有一个单词 `test` 和图注，缺乏图形证据。7 张有图形的样例中，ERDC 有 3 张重复徽标。ERDC 第 23 页新增了指向附录 A1、A2 的两条正确引用。按页命中不衡量裁剪像素精度。这批样本不能估计所有英文论文的准确率。
- 另测 9 个 algorithm2e 单页样例，取自 TeX Live 2026 的 `algorithm2e/algorithm2e.pdf` 第 4、5、6、9、11、12、13、14、15 页，按原 PDF 页序拆成独立输入。行号连续性只检验行组织，尚未对每一步公式做全文标注。
- 扫描回归沿用 [ODL 和英文论文标注](scan-numeric-optimization.md)，总计 323 次页面与分辨率组合，包含重复渲染。216 dpi 的 200 页 ODL 上，IoU ≥ 0.5 匹配 55/55 张表，54/55 张表的行列数和合并结构完全匹配，非空单元格 1560/1652，158 个无表页零误报。另有 42 页各复测两档分辨率。13 个英文论文页在 144、216、300 dpi 输入下，常规数字分别匹配 104、108、108 个，分母均为 108。Attention 稀疏表分别为 92、95、95 个，分母均为 95。
- 已确认的边界包括 ASME 的整页横置插图仍会漏检，扫描页 ODL 132 的照片仍可能截边，ODL 116 的图片范围可能包含邻近正文。低清扫描件中的数字错误仍存在。

## 实现要点与开销

1. 稀疏消融表用完整基准行提出列位置，再用跨表横线、表头和其他行验证。空白保留原样。分组表头同时校验父标题和下级列的几何关系。
2. 附录公式依赖独立编号和公式上下文。跨栏行号黏在编号上时，只读取局部字形核实。算法步骤缩紧公式取样的垂直范围，减少相邻行干扰。
3. 对可能的无标点图注，只读取图号和标题开头的局部字形，检查实际字距并验证附近图形。宽图沿连续图形扩展，以白列和栏边界为限。只需判断有无图形时，证据充足就停止扫描。表格仍保留完整统计。
4. 图注的文献引用沿用 `referenceGraph`，偏移量按所属块原文的 UTF-16 计算。客户端应按 `sectionIndex` 和 `blockIndex` 查找来源，允许来源为图注。图注开头的图号不产生自引用。

在同一台 Mac 上使用 Release、单任务、每份 PDF 独立启动 CLI，交替运行两版各 5 轮。每轮合计 6 篇论文的耗时，取 6 个进程中的最大 RSS，最后分别取中位数。

| 指标 | 基线 | 当前 |
| --- | ---: | ---: |
| 83 页总耗时 | 2.163 s | 2.157 s |
| CPU 时间 | 2.396 s | 2.400 s |
| 峰值 RSS | 61.72 MiB | 60.84 MiB |

两次对照的耗时差都小于 0.4%，方向不一致，按持平处理。此处关闭 OCR 和 LaTeX，不能推断扫描识别或公式模型的端到端速度。

## 复现

先按[六篇论文的哈希与导出步骤](scholarly-regression.md)生成 `work`、`cli` 和 `input`。核心检查可单独运行 `python3 tools/check_english_papers.py "$work"`。下面的完整检查需要 TeX Live 2026 文档，在仓库根目录使用 Bash 运行。

```bash
set -e
td="$(kpsewhich -var-value=TEXMFDIST)/doc/latex"
layouts=$(mktemp -d)
extra=$(mktemp -d)
for name in revtex/sample/{aapm/aapmsamp,aps/apssamp,aip/aipsamp,sor/sorsamp} \
  acmart/samples/sample-{sigconf,sigplan,sigconf-authordraft,acmsmall-conf} \
  jmlr/pmlr-sample prtec/PRTEC24-template asmejour/asmejour-template \
  asmejour/asmewide_example/asmejour-wide-equation-examples; do
  "$cli" "$td/$name.pdf" --no-ocr --jobs 1 -o "$layouts/$(basename "$name").json"
done
for name in quantumarticle/{quantum-template,quantumview-template} \
  philosophersimprint/sample resphilosophica/rpsample llncsconf/example/example_accepted_nocrop \
  erdc/sample ejpecp/sample cmpj/template pracjourn/pjsample univie-ling/templates/template-paper-english; do
  "$cli" "$td/$name.pdf" --no-ocr --jobs 1 -o "$extra/${name//\//_}.json"
done
python3 tools/check_english_papers.py "$work" --templates "$layouts" --holdout "$extra"
```

检查器分别报告 25 项回归条件和留出集的图例匹配数。留出集包含的纯文字占位图始终计入图例分母。计时需要将 `before`、`after` 分别设为两个 Release 可执行文件路径。

```bash
python3 tools/benchmark_equations.py "$before" "$after" \
  "$input"/{adam,attention,bert,kfed,li24ca,mask-rcnn}.pdf \
  --mode layout --repeat 5 --out "$(mktemp -d)/bench"
```
