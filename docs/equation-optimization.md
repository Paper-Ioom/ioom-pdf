# Ioom PDF 复杂公式识别优化记录

2026-12-26 · v0.3-dev · macOS arm64 · 本地 Release 构建

本文记录第一轮结果。后续的[开源方案对比和多字体复测](formula-ocr-comparison.md)将字母对照组的原图保留上限从 21 条收紧到 4 条，并检查每条已正确的公式是否保持正确。

本轮分别检查三件事。阅读器能否选中完整表达式，导出的公式是否保留原有数学结构，额外验证会增加多少等待时间和内存。基线为本轮修改前保存的 CLI 和 Python 识别程序，模型与字体环境相同。

## 一、检测到公式后，还要核对边界和内容

OpenDataLoader 的 200 个单页 PDF 中，23 页有 58 个公式标注。关闭 OCR，所有页面都参与评分。使用 IoU ≥ 0.5 和最大一对一匹配，合并两个公式的框至多命中一次。

| 评分对象 | 检测数 | 命中 | 召回率 | 精确率 |
| --- | ---: | ---: | ---: | ---: |
| 修改前的完整框 | 45 | 29 | 50.0% | 64.4% |
| 修改后的完整框 | 58 | 38 | 65.5% | 65.5% |
| 修改后的主体选区，缺失时用完整框 | 58 | 58 | 100.0% | 100.0% |

**按原口径新增 9 处命中。** 最初的 29 个未命中中，13 个没有交集，16 个已有交集但重叠不足或被合并。先补靠左的微分式、积分限、轮廓箭头和跨行续式，再分离各自带编号、基线成对的相邻公式。含统计量的说明句也加了反例。

阅读器仍用 `region.bounds` 预览带编号的原文，用可选的 `block.equationBodyBounds` 选择表达式。两者均为正向页面左上角起算的点坐标。只在能分离编号时填写新字段，旧 JSON 缺少字段仍可解码。58 个框中有 32 个提供了独立选区。完整框有 20 个未达原阈值，主体选区单独计分。这批页面参与了调试，两种得分都不能推断新论文的整体转写准确率。

旧版 TeX 输出有时会把 1×1 的单色蒙版拉长，作为分数线或根号横线。识别程序先检查大小、位深和颜色空间，再复用现有的几何规则。无需解码这些图片。单独核对三页中的四条公式，覆盖并列偏导分式、根号内的余弦平方、分子含小分式的复合分式和带下标的极限。函数名还要检查字体、基线和词边界，避免从英语单词中取出 `cos`。

## 二、扫描识别要同时检查误写和原图保留

| 样本 | 定位 | MathML 结构相同 | 保留原图 | 结构错误 |
| --- | ---: | ---: | ---: | ---: |
| 原有扫描集，修改前 | 96/96 | 94 | 2 | 0 |
| 原有扫描集，修改后 | 96/96 | 96 | 0 | 0 |
| 字母对照组，修改前 | 84/84 | 56 | 12 | 16 |
| 字母对照组，修改后 | 84/84 | 63 | 21 | 0 |
| 其中 Computer Modern，修改后 | 42/42 | 42 | 0 | 0 |
| 其中 TX，修改后 | 42/42 | 21 | 21 | 0 |

**逐条对照能看出代价。** 旧版错写的 16 条中，4 条得到正确转写，12 条改为保留原图。旧版保留原图的 12 条中，8 条得到正确转写，4 条仍保留原图。旧版正确的 56 条中，51 条保持正确，另有 5 条因为证据不足改为保留原图。净增加 7 条正确转写，保留原图增加 9 条。这 5 条回退是下一轮提高 TX 转写率时优先检查的样本。

原有扫描集由 28 个不同表达式生成，包含两种字体及 150、300 dpi。新增组用三对仅改变拉丁 v 和希腊 ν 的公式，覆盖上下标、分子、嵌套下标，两种字体各按 120、150、180、210、240、300、360 dpi 栅格化。分辨率变化会重复使用相同公式。两组均为清晰排版的开发样本，尚未覆盖倾斜、拍照、复印噪声和手写公式。

使用 KaTeX 比对 MathML 结构，保留变量、运算顺序、上下标和矩阵行列，忽略空白与部分样式。保留原图时仍可跳回 PDF，但没有转写成功。严格模式会为这些样本报错。`--allow-source` 允许原图保留，仍拒绝错误转写、漏检、多余编号和顺序错误。

### 这轮有效的判断依据

1. 同一结果连续出现两次仍可能错。一次 TX 样例在第三个尺度才恢复嵌套下标。只有初始两个尺度的紧凑 LaTeX 完全一致，且两次平均解码损失均不超过 0.0075 时，才提前结束初始投票。损失阈值只适用于本次测试的模型，并非校准后的错误率。
2. 低损失也不能单独决定相似字母。TX 的分子里出现过多个尺度一致把 v 读成 ν。现在仅在可定位的单个等号右侧或相应分子开头，用等号宽度估计字形尺度，测量左笔画向下的横向移动和弯曲。纠正需要相同位置的候选支持，其余字符和上下标也要重复得到确认。其他位置继续走跨尺度复核。
3. 错误转写和缺失转写都要报告。碰到笔画证据不足、候选不支持或其他符号同时发生分歧时，保留原图。TX 对照组目前仍有一半无法转成可靠的 LaTeX，优先继续处理分子和低清晰度的细笔画。
4. 快速解码必须对照逐符号结果。实验中一次性验证整个预测序列，四个探针各有 4 至 27 个符号与逐步解码不一致，已放弃。当前只提前结束已经触发重复文本检查的解码循环，并在下一步调用前释放上一步的输出数组。

## 三、性能对照

运行环境使用本地 CPU。每次重新启动 CLI，固定 `--jobs 1`，每个文件按前后版本成对运行，按文件和轮次交替顺序。计时包含进程启动、解析、模型加载和 JSON 写出。采用每轮全批总时间的中位数。内存由 `wait4` 取得，每轮取最大单次 RSS，再报告轮间中位数。这个数不能表示同时运行的所有进程的内存总和。

| 模式 | 文件与页数 | 轮数 | 墙钟时间，秒 | CPU 时间，秒 | 峰值 RSS，MiB |
| --- | --- | ---: | ---: | ---: | ---: |
| 原生版面 | 10 份 101 页 | 3 | 2.517 → 2.515 | 2.769 → 2.766 | 66.0 → 65.5 |
| 原生版面及 LaTeX | 10 份 101 页 | 3 | 8.283 → 8.371 | 8.449 → 8.546 | 421.6 → 436.9 |
| 扫描件及 LaTeX | 10 份 10 页 | 2 | 97.164 → 90.357 | 183.717 → 170.279 | 565.3 → 544.8 |

原生组包括 Attention、BERT、Adam、Mask R-CNN、软件学报样本、k-FED、li24ca 及 ext-cm、ext-tx、verify 三个排版样本。前两种模式关闭页面 OCR。扫描组启用页面 OCR，本机 Vision 创建图像表面失败，沿用 Tesseract 英文回退。公式模型保持两线程。性能快照随后只补了原生文本层的 Palatino 函数名规则，扫描识别路径未改动。

扫描组的两轮墙钟时间分别从 95.04 秒降到 88.48 秒、从 99.29 秒降到 92.24 秒。中位耗时降低 7.0%，CPU 时间降低 7.3%，峰值 RSS 中位数降低约 20 MiB。原生版面的中位耗时基本持平。原生 LaTeX 的中位耗时增加约 1.1%，峰值 RSS 中位数增加约 15 MiB。小样本有运行波动，不能推断其他文档也会取得相同收益。比较耗时时要保留每个文件的记录，防止短公式带来的收益掩盖某些文档变慢。

另对 15 份原生 PDF 的 150 页检查 JSON、Markdown 和引用。人工标注的 146 条行间公式和 36 条行内公式通过，KaTeX 检查通过 3,691 项。渲染成功只表示语法可用。与基线对比时，忽略新增可选字段后有一篇论文的两段求和推导改为行间公式。另逐一检查 152 个原生主体框，框外的字形中心只属于编号。这个检查不能排除笔画边缘被裁。

## 四、复测方法

本轮 171 项 Swift 和 46 项 Python 测试通过。在仓库根目录运行。先按[原有验证流程](scholarly-regression.md#image-only-regression-2026-12-26)准备本地模型、`cli`、`py`、`renderer`、`work` 和原有扫描集。将 `corpus` 指向含有 `pdfs` 和 `ground-truth/reference.json` 的本地目录。

```sh
swift test --disable-sandbox
PYTHONPATH=tools "$py" -m unittest discover -s tools -p 'test_*.py'
python3 tools/check_equation_regions.py "$corpus" "$work/regions" --engine "$cli" --check-formulas
python3 tools/check_equation_regions.py "$corpus" "$work/regions" --body
"$py" tools/check_scanned_math.py "$work/articles" --katex "$renderer" --include-tx
```

生成成对样本并跑完整 CLI。以本轮保留原图的数量为上限，后续增加任何原图保留都会触发失败。去掉 `--max-source 21` 则要求全部转写正确。

```sh
mkdir -p "$work/letter-exports"
for family in cm tx; do
    extra=""
    if [ "$family" = tx ]; then extra='\def\TX{1}'; fi
    pdflatex -no-shell-escape -interaction=nonstopmode -halt-on-error \
        -output-directory="$work/typeset" -jobname="letters-$family" \
        "$extra\input{Tests/Fixtures/LetterPairs.tex}"
done
"$py" tools/check_scanned_math.py "$work/letters" --letter-pairs --generate "$work/typeset"
for src in "$work/letters"/*.pdf; do
    "$cli" "$src" --latex --jobs 1 --math-ocr-root "$PWD" --overwrite \
        -o "$work/letter-exports/$(basename "$src" .pdf).json"
done
"$py" tools/check_scanned_math.py "$work/letter-exports" --letter-pairs --katex "$renderer" --max-source 21
```

对照测试前，分别保存两个版本的可执行文件和识别程序。仅保存旧二进制会让它调用新的 Python 程序。将 `old_cli` 和 `old_root` 设为旧版本路径，每个根目录都应有自己的 `tools/formula_ocr.py` 和同版本的模型环境。将 `native_dir` 指向存放对照用原生 PDF 的目录，文件名互不重复。每次运行使用新的输出目录，保留 `samples.jsonl`、`summary.json`、两版日志和最后一轮 JSON。

```sh
python3 tools/benchmark_equations.py "$old_cli" "$cli" "$work/scans"/*.pdf \
    --before-root "$old_root" --after-root "$PWD" --mode scan --repeat 2 --out "$work/timing-scan"
for mode in layout latex; do
    python3 tools/benchmark_equations.py "$old_cli" "$cli" "$native_dir"/*.pdf \
        --before-root "$old_root" --after-root "$PWD" --mode "$mode" --repeat 3 --out "$work/timing-$mode"
done
```

下一次改动前应保留一组未参与调试的真实扫描页。事先固定可接受的错误转写数、保留原图比例和时间预算，按字体及结构分别报告结果，再决定是否扩大自动纠正的适用范围。
