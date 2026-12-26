# 从开源 OCR 到 Ioom 的公式字形复核

2026-12-26 · v0.3-dev · [前一轮基线](equation-optimization.md)

本轮在 52 份无文本层的合成 PDF 中检查了 348 个带编号公式实例。正确转写从 272 条增至 **337 条**。新版保留原图 11 条，未发现错写、漏号或 KaTeX 渲染失败。样本用于定位和修复，多个实例来自同一个表达式。这个数字描述开发集覆盖情况，不能外推到真实论文。

[后续整页复测](scan-page-validation.md)将同一批样本的正确转写提升到 346 条，并增加三篇论文的整页测试。以下保留本轮的统计口径和参数。

## 问题定位

在低分辨率的数学斜体中，拉丁字母 v 和希腊字母 ν 的局部笔画可能只差一两个像素。前一轮字母对照组中，有 21 条仅保留原图。将修改前的识别程序逐条重跑，记录每个尺度的输出、损失及退出位置，得到以下互斥分组。

| 退出原因 | 条数 | 实际观察 |
| --- | ---: | --- |
| 左侧笔画形状不确定 | 11 | 只量左笔画的弯曲和偏移，模糊后两类容易重叠。 |
| 几何判断与解码候选冲突 | 7 | 字形支持 v，所有有效候选都缺少相同位置的 v。其中 6 条出现在分子。 |
| 其余部分缺乏重复证据 | 3 | 还出现了 a 与 α、z 与 ζ 等分歧。更换一个字母无法保证整式正确。 |

## 查了哪些项目

以下链接指向实现或项目文档。这里列出的是可迁移的方法，各项目没有给出 Ioom 数据上 v 与 ν 的识别结果。

| 项目 | 可核查的做法 | Ioom 的取舍 |
| --- | --- | --- |
| [Leptonica 字符分类](https://tpgit.github.io/Leptonica/jbclass_8c.html) | 让字形与样本对齐，用相关性等方法比较候选。 | 对不确定字符做小范围平移，用归一化的灰度笔画比较两个字母。 |
| [Tesseract 图像质量指南](https://tesseract-ocr.github.io/tessdoc/ImproveQuality.html) | 小区域可单独选择分割模式，保留适当白边。 | 复用现有带白边、两倍放大和数字括号白名单的单行 OCR，增加合法但重复的编号候选。 |
| [PaddleOCR 版面检测](https://github.com/PaddlePaddle/PaddleOCR/blob/main/docs/version3.x/module_usage/layout_detection.en.md) | 部分模型将公式与公式编号划为两个类别。 | 沿用分开的主体框和编号框。修正编号时无需重新解析整页或改写表达式。 |
| [MathNet](https://github.com/felix-schmitt/MathNet) | 多字体合成数据与真实论文数据分别评估，扩展的 im2latex 数据集包含 30 种字体。 | 增加字号、字体和分辨率对照。单独记录没有参与参数调整的字体。 |
| [UniMERNet 的 CDM](https://github.com/opendatalab/UniMERNet/blob/main/cdm/README.md) | 将预测和参考 LaTeX 渲染成图，再按字符及位置匹配。 | 借鉴局部视觉证据。本轮使用 KaTeX MathML 结构比对，未运行 CDM，也不依赖推理时存在标准答案。 |
| [pix2tex 推理入口](https://github.com/lukas-blecher/LaTeX-OCR/blob/main/pix2tex/cli.py) | 使用尺寸预测器迭代调整输入宽度，再生成表达式。 | 保留现有多尺度候选。已有样例在不同尺度下均误读同一字母，本轮没有增加全式解码次数上限。 |

实现使用已有的 NumPy、Pillow、PDFium、ONNX 模型以及本地页面 OCR。没有引入外部识别服务、额外的神经网络权重或运行时 TeX 依赖。

## 具体改动

**先确定切图位置。** 在整式里只处理一个有歧义的目标。等号必须唯一，带上下标的目标字母须紧跟等号或位于分子开头。以等号两条横线的外接高度除以横线宽度，估算相邻小写字母的高度。六种字体中，小写字母高度约为等号宽度的 0.71 到 0.92 倍。把这些字体按比例分为三组，相邻组允许重叠。落在重叠区时比较两个尺寸组，保留拟合较好的一组。公式文件名、字体名称和样例编号都不参与判断。

**按字母比较轮廓。** TX 和 PX、STIX 和 Libertinus、CM Bright 和 Pazo 各为一组。每种字体取本机 TeX 排版的独立 v 和 ν，按 18 单位高归一化，在 11 个高度记录两笔的左右边界。首次使用时在内存中插值并模拟采样模糊。每组在三个尺度取 24 × 24 的灰度图，每个尺度比较 49 个平移位置。先对组内同一个字母的两个得分取最大值，再比较两个字母。若最高相似度低于 0.94，普通 v 和 ν 沿用跨尺度检查。若匹配到模板但两字母差距不足 0.010，保留原图。这些阈值来自当前样例，不能当成识别正确的概率。

**限制大写改动。** 单独检查模型读成 V 的目标。从第一个有墨迹的像素起，在等号宽度的前 44% 内量连续笔画高度，避开右侧下标及分数线。只有测量结果落在等号宽度的 55% 到 100% 之间且不含上界，才质疑大写。此时需要强字形证据才能替换。高度本身无法区分 v 和 ν。对确实较高的 V 保留大小写，只有其他符号出现低损失分歧时才在同样读出 V 的候选中复核。

**复核整式。** 最高相似度至少为 0.95 且领先另一个字母至少 0.025，才可独立补回所有候选都误读的字母。弱匹配须有同一位置的解码候选支持。去掉该字母，至少两个尺度须对余下部分给出相同结果且损失不高于 0.02。若只有两票、最佳支持票损失高于 0.0075，而另一读法损失更低，则需要额外证据。只替换目标位置，保留命令名、左侧大写字母以及原有上下标。重复缩放到同一输入上限的结果不能增加支持票。

**复查重复编号。** 出现如 (4)、(6)、(6) 的序列时，行号顺序只能决定复读哪一块。要求同列、相邻、纯整数、上下编号差为二且缺号未在该列出现。局部 OCR 也读出 (5) 才允许替换。跨列、字母后缀、页边、编号重启和没有明确缺口的重复均不推断。复用每页至多六次的局部复读预算。

## 验证与代价

同一套 CLI 采用单个解析任务，严格检查每个编号、顺序及 KaTeX 生成的 MathML 层次。忽略冗余分组和排版间距，不检验数学等价。保留原图单列，不算转写成功。以下均为程序生成的清晰印刷体扫描，公式会跨字体和分辨率重复出现。

| 集合 | 修改前正确 | 修改后正确 | 修改后原图 | 说明 |
| --- | ---: | ---: | ---: | --- |
| 原有复杂公式 | 96/96 | 96/96 | 0 | 28 个不同表达式，Computer Modern 和 TX，150 与 300 dpi。 |
| 10 pt 字母对照组 | 63/84 | 80/84 | 4 | Computer Modern 和 TX，七档分辨率。原先正确的 63 条全部保留，17 条原图恢复为正确转写，未出现错写。 |
| 11 pt 新公式 | 24/48 | 48/48 | 0 | Computer Modern、txfonts、newtxmath、pxfonts，192 和 264 dpi。第一版模板得到 42/48，随后补了 PX 和重复编号复读。 |
| 11 pt 同式换字体 | 31/48 | 48/48 | 0 | Pazo、STIX、CM Bright、Libertinus，168 和 288 dpi。原有 9 条错写、8 条原图。 |
| 12 pt 大小写混排 | 58/72 | 65/72 | 7 | 六种字体，180 和 270 dpi。旧版有 10 条错写、4 条原图。新版无错写，36 个大写 V 对照均正确。 |
| **合计** | **272/348** | **337/348** | **11** | 修改前另有 53 条保留原图、21 条结构或编号错配、2 条编号缺失。 |

Swift 测试 172 项和 Python 测试 57 项均通过。52 份导出的阅读器渲染检查包含 337 个行间公式和 11 个原图块。

11 pt 第一批早期按编号建字典，两个 (6) 会让后值覆盖前值，得出 26/48 和 44/48。正式脚本遇到重复会报错，并按首个编号评分，分别为 24/48 和 42/48。修复后这组没有重复编号。

### 迭代中发现的回退

1. 初版只测量 TX 与 PX。把同一套 11 pt 公式换成 Pazo、STIX、CM Bright 和 Libertinus 后，原来 31 条正确、8 条原图、9 条错写，变成 12 条正确、30 条原图、6 条错写。21 条原本正确的结果被拦截。检查失败图块发现，固定取图比例使部分字体的下标或空白进入模板窗口。改为按等号比例分组，同时区分大小写，复测得到 48/48。此后这批纳入开发集。
2. 另取 12 pt 的新表达式，加入真正的大写 V、分子和同式混用大小写。六种字体中，Fourier、KP Fonts 和 Arev 未参与上一步轮廓调整。首次测试由 58 条正确、4 条原图、10 条错写变为 61 条正确、2 条原图、9 条错写。仍有 7 条把小写读成大写，且新增一次将 t 写成 l 的错误。于是增加笔画高度检查和余下部分的分歧复核。这批最后一次复测也属于开发回归。
3. 增加整式复核后，复杂扫描集曾退回到 95/96。TX 300 dpi 第 11 式在放大时丢掉了嵌套上标。对存在竞争读法且需要第三票的情况，改在原有 16、19、21 三个目标高度之间取 18 和 20，避免继续放大。按分支记录重跑了受影响的四份 PDF。只有这一处结果改变，重新汇总全部导出后恢复 96/96。
4. 衡量改进时，先核对原本正确的每一条，再看新增转写里有没有错写。只核对正确条数或能否渲染，会遗漏从原图变为错误 LaTeX 的回退。后续应在独立的真实扫描页检验上述经验边界，单列旋转、复印噪点、无编号及多行公式。

### 10 pt 字母组仍保留原图的 4 条

| TX 样例 | 复核结果 |
| --- | --- |
| 120 dpi，第 1 式 | 两个轮廓的得分太接近。候选中还同时出现 z 与 ζ、x 与 χ 的分歧。 |
| 120 dpi，第 3 式 | 分子轮廓略偏向 v，但候选只给出 ν，达不到独立纠正的阈值。 |
| 120 dpi，第 5 式 | 下标里的 a 与 α 有冲突，缺少对其余部分的两次低损失确认。 |
| 360 dpi，第 6 式 | 轮廓支持 ν，但 a 与 α 及嵌套上标的读法不一致。 |

最初的局部字形方案得到 79/84。TX 180 dpi 第 1 式因 z 和 ζ 的分歧保留了原图。增加按需的小尺寸复核后，两个不同尺寸对其余部分给出一致的低损失结果，恢复为正确转写。剩下 4 条中，后两条仍涉及 a 和 α 或上下标。继续放宽 v 和 ν 的阈值无法解决它们。

### 12 pt 大小写组仍保留原图的 7 条

| 字体 | 仍需核对 | 原因 |
| --- | --- | --- |
| Arev | 180 dpi 第 4、6 式，270 dpi 第 4、5、6 式 | 识别器读出大写 V，主笔画高度与之矛盾。现有轮廓不足以确认是 v 还是 ν。 |
| TX | 180 dpi 第 5 式 | ν 的轮廓清楚，末尾的 t 和 l 有争议，无法独立确认整式。 |
| CM Bright | 270 dpi 第 4 式 | 多个尺寸对左侧 p 和 ρ、右侧大小写的组合读法不一致。 |

这组 58 条原来正确的公式全部保持正确。分字体看，Computer Modern、Fourier、KP Fonts 各 12/12，TX 和 CM Bright 各 11/12，Arev 为 7/12。真正的大写 V 未被改成小写，原有的分母 x 与 χ 错误也在复核时纠正了。面对不熟悉的字体，字母高度可用于拒绝明显不符的结果，仍需其他信息判定具体字母。

## 性能对照

同机 macOS arm64 Release 构建，使用相同模型和相同的 14 份字母对照扫描 PDF，共 84 个公式实例。每次启动新 CLI，固定 `--jobs 1 --latex`，两轮按文件交替先后顺序。分别保存修改前后的二进制和 Python 程序。下表列出整批墙钟耗时、CPU 总时间，以及每轮所有单次运行中最高的 RSS。峰值来自 `wait4`，不加总并发进程。

| 轮次 | 耗时，秒 | CPU 时间，秒 | 峰值 RSS，MiB |
| --- | ---: | ---: | ---: |
| 第一轮 | 118.18 → 108.62 | 161.54 → 147.72 | 471.2 → 437.3 |
| 第二轮 | 115.73 → 109.92 | 159.77 → 148.55 | 478.3 → 505.7 |
| 中位数 | 116.96 → 109.27 | 160.66 → 148.13 | 474.7 → 471.5 |

两轮整批耗时分别减少 9.56 和 5.81 秒。中位耗时减少 6.6%，CPU 时间减少 7.8%。第二轮最高 RSS 增加了 27.4 MiB，没有稳定的内存下降证据。两轮只能反映这台机器当时的负载和这批清晰扫描件。保留计时记录时也要保留配套的识别结果，防止把跳过识别当作优化。

按字体拆开看，Computer Modern 组整批中位耗时从 61.41 秒降至 56.25 秒，TX 组从 55.55 秒降至 53.02 秒。上述计时只包含 84 条字母对照，不能推断整篇论文或其他字体的耗时。中间版的另一次对照为 90.42 秒和 86.78 秒。同一旧版在不同时段的计时差异明显，表中只比较同一轮的两个版本。计时后仅将争议分支的第二次复核从 22 改成 20。84 条中只有两条触发了该分支，均在第一次复核时通过，未执行改动的第二次复核。两份对应 PDF 已重跑，输出一致，未重复整批计时。

### 实际减少了多少次解码

另一次诊断保存 CLI 发给工作进程的 14 份相同请求，在两版 `ImageRecognizer._decode` 入口计数。所有尝试均计入，包括未形成有效候选的调用。逐条核对输出和保留原图的位置，两版均与各自 CLI 导出的 84 条结果相符。这次诊断未计入耗时表。

| 字体 | 修改前调用 | 修改后调用 | 减少 |
| --- | ---: | ---: | ---: |
| Computer Modern | 156 | 134 | 22 |
| TX | 144 | 135 | 9 |
| 合计 | 300 | 269 | 31 |

整式解码次数减少 10.3%。少数有分歧的样例需要额外确认，TX 组有两条使用了 6 次解码。局部匹配让其他样例可以提前结束。以上数字只包括公式模型，不包括页面文本和编号的 Tesseract 调用。

## 复现

按[扫描样本安装和生成步骤](scholarly-regression.md#image-only-regression-2026-12-26)准备 `cli`、`work`、`py`、`renderer`。原始字母对照组沿用[上一轮命令](equation-optimization.md#四复测方法)，本轮将 `--max-source` 收紧为 4。用 `--baseline` 指定旧版同批导出目录，可同时检查每个已识别正确的实例。如果旧版的编号重复或缺失，脚本会拒绝配对，须分别报告两次结果。

```sh
set -e
mkdir -p "$work/font-pdfs" "$work/font-exports"
for family in cm txfonts newtxmath pxfonts mathpazo stix cmbright libertinust1math; do
    extra=""
    if [ "$family" != cm ]; then extra="\\def\\FAMILY{$family}"; fi
    pdflatex -no-shell-escape -interaction=nonstopmode -halt-on-error \
        -output-directory="$work/font-pdfs" -jobname="probe-$family" \
        "$extra\input{Tests/Fixtures/ItalicFontProbe.tex}"
done
for family in cm txfonts cmbright fourier kpfonts arevmath; do
    extra=""
    if [ "$family" != cm ]; then extra="\\def\\FAMILY{$family}"; fi
    pdflatex -no-shell-escape -interaction=nonstopmode -halt-on-error \
        -output-directory="$work/font-pdfs" -jobname="case-$family" \
        "$extra\input{Tests/Fixtures/ItalicCaseProbe.tex}"
done
for suite in --font-probe --font-audit --case-probe; do
    "$py" tools/check_scanned_math.py "$work/font-scans" "$suite" --generate "$work/font-pdfs"
done
for src in "$work/font-scans"/*.pdf; do
    "$cli" "$src" --jobs 1 --latex --math-ocr-root "$PWD" --overwrite \
        -o "$work/font-exports/$(basename "$src" .pdf).json"
done
"$py" tools/check_scanned_math.py "$work/font-exports" --font-probe --katex "$renderer"
"$py" tools/check_scanned_math.py "$work/font-exports" --font-audit --katex "$renderer"
"$py" tools/check_scanned_math.py "$work/font-exports" --case-probe --katex "$renderer" --max-source 7
node tools/check_math_render.cjs "$renderer" "$work/font-exports"/*.json
```

用本轮修改前保存的 `old_cli` 和 `old_root` 做时间对照。两版使用相同模型、独立的识别程序。输出目录须为新目录。

```sh
python3 tools/benchmark_equations.py "$old_cli" "$cli" "$work/letters"/*.pdf \
    --before-root "$old_root" --after-root "$PWD" --mode scan --repeat 2 --out "$work/timing-letters"
"$py" tools/check_scanned_math.py "$work/timing-letters/after" --letter-pairs --katex "$renderer" \
    --baseline "$work/timing-letters/before" --max-source 4
swift test --disable-sandbox
PYTHONPATH=tools "$py" -m unittest discover -s tools -p 'test_*.py'
```
