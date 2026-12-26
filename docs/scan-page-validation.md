# 复杂公式识别复测 · 从字形到整页

2026-12-26 · Ioom PDF v0.3-dev · macOS arm64 · [上一轮多字体结果](formula-ocr-comparison.md)

本轮在同样的 52 份合成 PDF 上增加了 9 条正确转写，原来正确的 337 条均保留。另取三篇论文的 6 个完整页面，移除文本层后，按原页核对 11 个编号公式及一个无编号不等式。216 和 288 dpi 下各通过 12 条。两档分辨率复用了同一组表达式，论文页也参与了调试。下面将两组分开报告。

## 合成扫描件

按文件和印刷编号逐一配对。用阅读器的 KaTeX 比较 MathML 结构，沿用上一轮忽略空白与样式的口径。脚本会拒绝重复编号、编号错配、乱序和漏检。保留原图单独统计。

| 测试组 | 上一轮正确 | 本轮正确 | 恢复 | 本轮原图 |
| --- | ---: | ---: | ---: | ---: |
| 分式、矩阵、分段等复杂公式 | 96/96 | 96/96 | 0 | 0 |
| 10 pt 字母对照，7 档分辨率 | 80/84 | 82/84 | 2 | 2 |
| 11 pt 新表达式 | 48/48 | 48/48 | 0 | 0 |
| 11 pt 换字体 | 48/48 | 48/48 | 0 | 0 |
| 12 pt 大小写混排 | 65/72 | 72/72 | 7 | 0 |
| **合计** | **337/348** | **346/348** | **9** | **2** |

没有发现新错写、漏号或渲染错误。9 条增量中，5 条来自 Arev 宽字形复核，4 条来自同页其他公式提供的局部笔画证据。仍保留原图的两条都来自 120 dpi 的 TX 字体。

- 第 1 式的 v 与 ν 轮廓得分过近，候选还在 z 与 ζ、x 与 χ 之间摇摆。
- 第 3 式的分子略偏向 v，但模型给出的候选只有 ν。弱轮廓缺少独立支持，分子位置不参加同页投票。

这类样本适合用作拒绝误写的负例。下一轮应增加真实低分辨率文档和不同程度的模糊、倾斜或压缩，分开衡量错写率和回退率。

## 论文整页

使用[已有的论文版本](scholarly-regression.md#reproduce-the-six-paper-check)。先校验文件摘要，再用 PDFium 渲染完整页，保存为 95 质量的灰度图片 PDF，检查文本层确实为空。相同的 216 dpi 页面重新生成后，6 张逐像素相同。CLI 使用本机页面 OCR 和本地公式模型，检查原始 JSON。公式模型没有读取参考式、原论文文本或 PaperIoom 修订结果。

| 论文和原始页码 | 选取的公式 | 修改前 216 dpi | 本轮 216 dpi | 本轮 288 dpi |
| --- | --- | ---: | ---: | ---: |
| Adam，第 3 页 | (1) 至 (4) | 3/4 | 4/4 | 4/4 |
| Attention Is All You Need，第 4、5、7 页 | (1) 至 (3) | 1/3 | 3/3 | 3/3 |
| k-FED，第 3、4 页 | (1) 至 (4) | 0/4 | 4/4 | 4/4 |
| k-FED，第 4 页 | 左栏无编号不等式 | 0/1 | 1/1 | 1/1 |
| **合计** | **12 个选定表达式** | **4/12** | **12/12** | **12/12** |

旧版 216 dpi 的 12 个目标中，4 个正确，2 个转写错误，1 个保留原图，5 个缺失或没有绑定到正确的编号。另有两处算法内容误标为 (2)，均在目标位置以外。旧版的重复编号会使检查失败，表中仅列各目标在原位置匹配成功的数量。288 dpi 在调试中加入，未记录修改前的同批数据。另查两页纯图片的 Nash 文档，均完成 OCR，未生成行间公式块。这里没有对其他无编号公式、行内公式或整篇论文的召回率作估计。

整页检查比合成组多核对两件事。第一，来源框须覆盖指定公式的纵向中心，框中心偏差不得超过 10 个 PDF 点。第二，MathML 保留字母样式，普通 T、花体 𝒯 和黑板粗体不能互替。k-FED (4) 允许同样直立排版的 and 和 min 的两种 TeX 写法。无编号式按成对范数符号补充一份参考写法，以保留下标对整组的作用域。结构核验不证明任意表达式在数学上等价。

## 定位记录与取舍

1. **先看公式是否被完整裁出。** Adam 的相邻推导用编号中点分割时，上式求和下限会进入下一个裁剪框，第 (4) 式的加号被识别成上标。现在先在中点附近找真实空白。如果找不到足够宽的空白，仍用中点。单独编号须有稳定的正文右边距、与正文分离的间距和公式主体证据。页边可疑数字仅触发局部重读，每页最多六次。算法里的 `k(2)` 以及同一行重复的上标不能单独确立编号。
2. **同一页只借助已经独立确认的证据。** 宽字形仅在笔画高度与大写 V 矛盾、普通轮廓无法确定时重试。同页复核最多记录 64 个候选或参照。只检查同一位置的一个争议字母，其他符号与上下标必须来自当前裁图中的候选。还要核对有分歧的左侧或尾项的尺寸和灰度笔画。跨页、下标不同、多个参照互相冲突、笔画不符都会停止。恢复出的公式不会继续为别的公式投票。
3. **多次读成同一个错误也有可能。** k-FED (1) 的多个整式候选把花体放错位置，或全部读作普通 T。当两套字母在同式中发生冲突，仅对能找到唯一等号的短左侧做两次局部复读。两个尺度必须一致，去掉样式后还须得到两次整式支持。未验证的其他字符不改动。Attention 的 `step_num` 和 `warmup_steps` 则要求重复的单词上下文以及与数量和基线均吻合的横线，孤立的负号下标保持原样。
4. **无编号式也要单独验证。** 在 216 dpi 的 k-FED 第 4 页，页面 OCR 把数学笔画读成了英文单词。原有正文过滤会丢弃整行。仅对独立、近乎占满栏宽、包含高运算符片段的扫描行，检查同一高度的两条分数线及其上下笔画。单条横线、缺分母或紧贴正文都无法通过。288 dpi 时同式能被发现，却多出一个 `\right`。现在检查伸缩定界符的顺序与分组，失败时尝试两个更小宽度。两次低损失读数须一致，允许 ≤ 或 ≥ 的横线倾斜样式不同，关系方向、严格性和上下标必须一致。否则保留原图。

## 性能

使用相同模型，分别保留修改前和最终版的 CLI 及 Python 工作进程。每份 PDF 启动新进程，使用 `--jobs 1 --latex`，文件之间交替新旧执行顺序。以下记录整批墙钟耗时、CPU 总时间和每轮最高 RSS。RSS 由 `wait4` 取得，不能当作全部进程同时占用的总内存。并行跑回归检查的时间不计入对照。

| 样本 | 耗时，秒 | CPU 时间，秒 | 峰值 RSS，MiB |
| --- | ---: | ---: | ---: |
| 大小写组，第 1 轮 | 28.22 → 28.17 | 45.31 → 45.43 | 538.4 → 542.5 |
| 大小写组，第 2 轮 | 29.05 → 29.59 | 46.93 → 47.50 | 553.4 → 510.6 |
| 大小写组，整批中位数 | 28.63 → 28.88 | 46.12 → 46.46 | 545.9 → 526.5 |
| 216 dpi 论文页，单轮 | 66.77 → 39.01 | 118.50 → 61.38 | 636.0 → 515.1 |

大小写组固定 12 份 PDF 共 72 个实例，计时导出的识别结果仍为 65 → 72 条正确转写。整批中位耗时增加 0.25 秒，约 0.9%，CPU 时间增加 0.7%。峰值内存一轮增加、一轮下降。中间版本曾测得耗时减少 4.3%，最终版在另一时段复测未复现。不同负载下旧版自身的时间变化较大，只比较同轮结果。

6 个论文页的单轮耗时减少 27.76 秒，收益集中在 k-FED 第 3 页。旧版把算法里的符号也送去公式识别，该页有 4 个候选块和两个重复的错误编号。新版把 3 个编号和对应主体分开后，该页从 40.45 秒降到 8.03 秒。去掉这一页，其余 5 页合计从 26.31 秒增至 30.98 秒。Attention 第 7 页和 k-FED 第 4 页各补回一个漏检目标，耗时分别增加 3.67 秒和 3.93 秒。其他页面有升有降。单轮样本很小，这些数据不支持推算整篇论文的平均加速比。

## 运行环境

Swift 测试 176 项、Python 测试 72 项全部通过。最终 Release 构建对 65 份 PDF 共 66 页启用 OCR，未报告页面错误。合成组和两档论文页共 370 条转写通过严格 KaTeX 渲染检查，另有两个原图块。加入无编号式的版面检查后，逐份对照之前的公式 JSON，只有 216 dpi 的 k-FED 第 4 页发生变化。

本机使用 Tesseract 5.5.3 的英文数据、Python 3.13.5、pypdfium2 4.30.0、Pillow 13.0.0、ONNX Runtime 1.32.0 及阅读器本地的 KaTeX。沿用现有模型及 JSON 格式，没有增加网络调用。此环境下默认构建的 dSYM 生成受限，验证使用 SwiftPM 的 native 构建方式及 `-debug-info-format none`。未生成发布包。

## 复测步骤

从仓库根目录执行。按[原始扫描组](scholarly-regression.md#image-only-regression-2026-12-26)、[字母对照](equation-optimization.md#四复测方法)和[多字体组](formula-ocr-comparison.md#复现)生成三组扫描 PDF。以下命令沿用这些步骤中的 `cli`、`py`、`work` 和阅读器的 `renderer`。目录名可按本地位置替换，`corpus` 中放与摘要一致的 `adam.pdf` 和 `attention.pdf`。如同目录已有 `kfed.pdf`，可省略 `--kfed` 参数。

```sh
set -e
corpus=.build/paper-corpus
kfed=output/k-FED-Typeset.ioom/source.pdf
for dpi in 216 288; do
    scans="$work/papers-$dpi"
    out="$work/exports-$dpi"
    mkdir -p "$out"
    "$py" tools/check_scanned_papers.py "$scans" --generate "$corpus" --kfed "$kfed" --dpi "$dpi"
    for src in "$scans"/*.pdf; do
        "$cli" "$src" --jobs 1 --latex --math-ocr-root "$PWD" --overwrite \
            -o "$out/$(basename "$src" .pdf).json"
    done
    "$py" tools/check_scanned_papers.py "$out" --katex "$renderer" --kfed-inequality
    node tools/check_math_render.cjs "$renderer" "$out"/*.json
done
```

合成组的旧版导出可按组分目录保存。对照时给每条命令追加 `--baseline "$old_dir"`，可防止新增的正确结果抵消其他位置的退步。

```sh
"$py" tools/check_scanned_math.py "$work/articles" --include-tx --katex "$renderer"
"$py" tools/check_scanned_math.py "$work/letter-exports" --letter-pairs --max-source 2 --katex "$renderer"
for suite in --font-probe --font-audit --case-probe; do
    "$py" tools/check_scanned_math.py "$work/font-exports" "$suite" --katex "$renderer"
done
swift test --disable-sandbox
PYTHONPATH=tools "$py" -m unittest discover -s tools -p 'test_*.py'
```

用保留的旧版二进制和工作进程运行时间对照，`--out` 指向新目录。

```sh
python3 tools/benchmark_equations.py "$old_cli" "$cli" "$work/font-scans"/case-*.pdf \
    --before-root "$old_root" --after-root "$PWD" --mode scan --repeat 2 --out "$work/timing-case"
"$py" tools/check_scanned_math.py "$work/timing-case/after" --case-probe --katex "$renderer" \
    --baseline "$work/timing-case/before"
python3 tools/benchmark_equations.py "$old_cli" "$cli" "$work/papers-216"/*.pdf \
    --before-root "$old_root" --after-root "$PWD" --mode scan --repeat 1 --out "$work/timing-paper"
"$py" tools/check_scanned_papers.py "$work/timing-paper/after" --katex "$renderer" --kfed-inequality
```
