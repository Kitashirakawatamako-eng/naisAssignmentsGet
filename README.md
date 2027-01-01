# 作业速览

在 Mac 上查看 [学校任务](https://naisstu.schoolis.cn/Home#!/task/list/) 和课表。应用用各自的学校账号同步作业、提交状态、已发布成绩及附件。可切换中英文界面，使用本机模型翻译任务要求，详情中可展开老师原文。

## 从 GitHub 安装

1. 在[最新发布页](https://github.com/Kitashirakawatamako-eng/naisAssignmentsGet/releases/latest)下载 macOS 安装脚本包，解压整个文件夹。也可以在仓库页面点 **Code → Download ZIP**。
2. 双击文件夹里的 **安装并打开.command**。首次使用时如果系统提示安装 Apple 命令行工具，按提示完成，再运行一次。若无法双击，可以打开「终端」，输入 `zsh` 后加一个空格，将安装文件拖进终端，再按回车。
3. 安装完成后会打开 **作业速览**。进入 **设置**，填写自己的学校账号和密码，再点 **保存并验证**。学校要求验证码时，在应用里打开 **学校登录窗口** 完成验证，再点 **保存登录**。

支持搭载 Apple 芯片或 Intel 芯片、运行 macOS 14 或更新版本的 Mac。安装时需要联网下载 Python、翻译依赖和模型。Apple 命令行工具可按[官方说明](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools)安装，无需下载完整的 Xcode。

以后从 Finder 的个人「应用程序」文件夹打开作业速览。下载较新的源码后，再运行安装文件即可更新，应用会沿用已有记录。

## 使用

在主窗口按 **⌘1、⌘2、⌘3、⌘4** 可依次切换作业、课表、成绩和规划。首次打开时应用会加载页面，同一窗口内切回时会保留滚动位置和当前选择。按 **⌘R** 同步当前页面对应的数据，规划页同步作业。

- **作业**默认显示今天布置的任务，也可以查看昨天、近 3 天、近 7 天和本月。支持同时勾选多个科目、任务类型、提交状态，可把当前筛选里的待办导出为 Markdown。
- **规划**（⌘4）按北京时间排列本学期已同步的任务，独立于作业页筛选。学期热力图一列一周、一格一天，格子颜色越深表示任务越多。移到格子上可预览当天任务，点击只看当天，再点一次取消。点月份名称展开月历，切到周视图可直接看每天的任务数。点 **今天** 回到当前日期附近。
- **收起热力图**可把日历压成一行，给任务时间轴留出更多空间。默认显示本周，已选日期时显示该日期所在周。收起和展开会保留时间范围、筛选和滚动位置，应用也会记住上次的展开状态。悬停可看当天任务数，点击日期可筛选，再点一次取消。
- **任务状态配色**与作业列表一致。红色表示逾期，橙色表示今天截止，蓝色表示今天之后且在未来 72 小时内截止，靛蓝表示其余待办。青色表示已提交，绿色表示手动完成，紫色表示已评分，灰色表示仅记录、已归档等其他状态。同一天的不同状态各占一段，等宽显示。颜色深浅按当天任务总数分为 1、2、3、4 项及以上这四档。悬停查看各状态的数量，点 ⓘ 查看图例。
- **临期和逾期**可筛出已经逾期或未来 72 小时内截止的待办，时间轴用红字提醒。可按科目筛选，点击任务打开详情，右键可置顶或标记完成。没有截止时间的任务和仅记录项目按布置日排列，两种日期都缺失时，在学期视图点 **日期未定** 查看。
- **置顶**可从任务详情或列表右键菜单开启，分两种：**全局置顶**不受当前筛选影响，始终显示在列表顶部；**仅当前筛选**只在任务符合筛选条件时置顶。列表里实心图钉表示全局，空心表示筛选内。置顶状态会留在本机。
- **按紧急程度**排序时，置顶任务仍在最上方，接下来依次显示逾期和临近截止的任务。已标记完成的任务排在末尾。已批改的任务显示紫色标记，无论截止日期如何都只能查看。
- **任务详情**包含要点、截止时间、老师原文、附件和已发布成绩。作业列表与详情之间的宽度可拖动，应用会记住位置。
- **自动同步**需要应用保持运行。北京时间工作日 08:00–20:00，每分钟检查作业，每 5 分钟检查课表，每 15 分钟检查成绩。其他时段每半小时检查课表，每小时检查成绩。关闭主窗口后仍可同步，退出应用后暂停。
- **打开课表或成绩页**、回到前台或唤醒 Mac 时，应用会检查当前页的数据。若上次更新已超过一分钟，会优先刷新该页。检测到作业分数变化时也会提前检查成绩。正在进行的同步会先完成，遇到校宝限流或登录失效时会等待。关闭自动同步后仍可手动刷新。
- **课表**可查看今天、本周和下周。在 Mac 菜单栏可以看当前与下一节课，也可在应用内打开 **课表小窗**。打开应用同步后，右键桌面，选择 **编辑小组件 → 作业速览 / Assignment Overview → 课表 / Timetable**。小组件提供小号和中号，点击可打开完整课表。

连接暂时失败时，应用会保留上一次结果，并在同步时段自动重试。单条详情失败也会在下一轮补查。学校要求额外验证时，可以从设置打开学校登录窗口。图片和文档里的要求需要打开附件查看。

## 提交准备

- 在任务详情打开 **Submission → Writing this now**，把这一项标记为「正在写」。列表里会出现铅笔标记。
- **Add Files…** 可一次选多个文件，也可以直接把文件拖进详情页。文件只复制到本机 `data/submissions/<任务>/`，不会上传。
- **我的回答 · 校宝文字提交** 支持纯文字、纯附件或两者一起交。文字上限按校宝的 1000 字计算，换行保留，表情可能占两格。切换作业时各自的输入会保留到退出应用。
- 打开 **设置 → Collect AirDropped files** 后，标记期间新出现在「下载」里的文件（隔空投送默认落点）会自动加进当前作业。
- **手机交过，电脑补交**  打开作业详情，在 **校宝已提交** 核对原来的文字和附件。手机刚交完时可点 **刷新提交记录**。校宝上的附件默认全选，直接复用已上传文件，不下载或重新上传。
- **换一份文件**  取消勾选旧版，再点 **添加文件…** 选择新版。文件按校宝编号区分，同名文件也需分别勾选。上次留在本机的暂存副本默认不重复上传，可展开重新选择。
- **确认清单**  点 **核对并重交** 查看保留、新增、移除的文件及最终文字，确认后才写入校宝。附件合计最多 10 个，至少留一份附件或填写文字。已评分作业只读。
- **提交冲突**  发现其他设备有更新或老师刚评分时，应用会停止提交。若校宝没有返回明确的保存结果，请先刷新核对。切勿连续重交。

## 用 AI 助手修改答案

1. 选中作业，按原卷顺序勾选附件，也可用上下箭头调整。草稿按「AI Homework/科目/作业」存放。助手会按原卷章节、题号和小问顺序作答，把解答放在对应题目下。多文件草稿开头有可点击的目录。
2. 在 **额外要求** 或 **想怎么改？** 中输入要求。生成前勾选 **保留此次提示词文本**，以后可在任意作业里点 **常用提示词** 追加到输入框。可以编辑后再发，也可以删除已保存的提示词。
3. 每份新答案生成后的一小时内，点 **基于此版修改**，或在 **历史回答** 中选该版本旁的 **继续修改**。展开 **对话记录** 可回看这条对话里的要求和各版答案。输入改动后点 **生成修改版**，新版另存，原版保留。同名作业和从其他版本开始的修改各自独立。
4. 一小时按每版的生成时间单独计算。应用运行时清理过期对话，退出期间到期的记录在下次启动时清理。过期后仍可阅读和导出原答案。手动保存的常用提示词不随对话过期，只在当前校宝账号中使用。

## 在应用内读 Markdown

在 **AI 助手 → 打开 Markdown…** 或按 **⌘O**，可一次选择多份文件。新生成的草稿会自动打开。每份文档有独立的标签页和阅读位置，拖出标签即可并排对照。

在 **AI 助手 → 历史回答** 按日期浏览、按科目筛选，或按 **⌘F** 搜索作业标题和回答正文。搜索会显示命中词附近的原文。当前作业有历史记录时，点击「查看这份作业的回答」即可查看同科目、同标题的版本。版本按文件修改时间从早到晚编号，最新的排在前面。点「查看全部回答」返回完整列表。点卡片阅读，点右侧「…」导出或在访达中显示。旧草稿保留在原位置，查找记录只在本机进行。

工具栏可切换阅读和源码。用 **⌘+ / ⌘−** 放大缩小、**⌘0** 恢复原大小、**⌘F** 查找、**⌘R** 重新读取文件。公式由应用内置的 KaTeX 离线排版，支持 `$…$`、`$$…$$`、`\(…\)` 和 `\[…\]`。草稿与导出文件均保留原始 Markdown 和 LaTeX。

## 账号与隐私

- **设置 → 学校账号** 可以添加多个账号。每个账号的登录会话、作业、成绩、附件和报告都保存在 `Users/<账号>/`，互相看不到；自动登录凭据在钥匙串里也按账号分开。切换账号会重启应用。
- 校宝同步通过 `naisstu.schoolis.cn` 进行，附件只从 `*.schoolis.cn` 下载。使用 AI 助手时会按下方说明连接你配置的服务。
- **设置 → AI 助手** 支持 Google Gemini 和兼容 OpenAI 的服务。密钥按服务商保存在本机钥匙串中。额外要求按作业记住，跨作业复用需手动保存常用提示词。
- 点 **生成** 会将作业正文、额外要求和所选文件内容发送到所选服务。点 **生成修改版** 会发送原作业正文、文件名、选中的上一版答案、同一条对话近一小时的要求和本次修改要求，原附件不会自动重传。生成和修改都不会向校宝提交作业。
- PDF 和图片会在本机转为页面图。长文档每批最多 8 页，邻批重叠 1 页，并承接前一批的结尾。一次最多 40 页，超出时会在发送前提示拆分。Office 文件可用 LibreOffice 整页渲染，未安装时会提取文字，幻灯片还会提取内嵌图片。提取的文字每份最多 9 万字符。

## 主题和图标

在 **设置 → 外观** 选择主题，设置窗口和主界面会立即换色，保留当前滚动位置和已填内容。小水獭、古生物海湾和海洋白使用浅色界面，经典玉绿跟随系统深浅色。菜单栏和悬浮课表会按系统外观调整强调色。

首次使用时，程序坞显示抱书水獭。选择主题时会切换到配套图标，随后可以单独改选图标。像素小水獭和像素奇虾共用「图标背景」开关，关闭后使用透明底。应用重启后会恢复上次的选择。访达始终使用应用包内的抱书水獭图标。

## 本机文件

应用安装到 `~/Applications/作业速览.app`。已下载的附件默认按任务复制到 `~/Downloads/作业速览/`。可在 **设置 → 附件存储位置** 更换目录，或在作业详情点 **打开附件文件夹**。每个学校账号的数据分别在 `~/Library/Application Support/作业速览/Users/<账号>/`，换附件目录时会重新复制当前任务附件，已保存的文件留在原位置。自动登录凭据由 macOS 钥匙串保管。

在 macOS 桌面右击并选择 **编辑小组件**，搜索 **作业速览**，可添加置顶作业、课表和下一节课。置顶作业沿用应用里的全局和筛选内置顶规则。小组件随应用主题切换，macOS 启用单色或系统着色时按系统样式显示。

新增的「我的速览」和「第二个速览」可分别选择作业截止时间、学期 GPA、课表、下一节或置顶作业。中号组件点「编辑」即可切换，小号组件在 **设置 → 桌面小组件** 切换。同名组件共享选择。两个速览可单独选择跟随主题、薄荷绿、天蓝、淡紫、蜜桃或玫瑰色。选择「置顶作业」后，还可指定全部可见置顶、仅全局、仅当前筛选或单项作业。截止时间只列出未完成且尚未到期的作业，置顶优先，同组按截止时间排序。GPA 小组件显示校宝公布的本学期 GPA。

应用会在内容变化时通知对应小组件，并每分钟核对共享数据。小组件会预排上下课、作业截止和跨日变化，同时请求系统在 15 分钟后重新读取数据。实际桌面刷新时间由 macOS 决定。GPA 下方显示校宝成绩数据的更新时间。

在 **设置 → 桌面小组件** 可查看系统检测到的组件数量。若组件消失或内容不更新，点 **检查并刷新小组件**，应用会检查扩展注册并重新发布当前数据。若系统显示为 0 个，请从桌面的「编辑小组件」重新添加。设计稿、功能入口及本轮检查步骤见 [设计与验收说明](DESIGN_REVIEW.md)。

在 **成绩** 页可同步当前学期的校宝动态成绩、已发布的任务分数和待评分项目的满分与类别。选择 **课程成绩 → 成绩构成** 可查看考勤、参与度、作业、考试等校宝计分类别的权重、均分、走势和换算表。选 **成绩记录** 按类别筛选或搜索标题、日期，筛选不会改变 GPA。在左栏切换课程会保留当前栏目。**成绩工具 → 导入校宝成绩采集文件** 支持选择包含校宝原始成绩响应的采集目录。同步和导入只存成绩所需字段。

### 反推一门课要拿多少分

在 **成绩 → 单科反推** 里选课，也可以直接点逐项试算中课程右侧的 **单科反推**。

1. 在「我想达到」选这门课的目标绩点，或选「自定总评」输入百分数。点「保住当前绩点」可以看保档需要几分。
2. 在「要算哪项」选期末或具体任务。结果按原满分显示。其他待评分项目沿用 GPA 试算中的预估，已固定项不会变动。展开下方设置可核对权重、计分次数和其他项目得分。
3. 单项满分仍不够时，可选「剩余各项一起算」，查看同一得分率下每项的原始分数。点「把分数填入 GPA 试算」可以查看对学期 GPA 的影响。

「下一次新任务」单独从已公布成绩出发，不计入其他待评分项。选择类别并填入满分即可。展开「如果还有多次同类任务」可测算连续多次需要的均分和次数。

### 在成绩页试算 GPA

**成绩** 页顶栏显示校宝公布的动态 GPA，工作区显示本地试算。圆点表示预估值，竖线标出目标，标尺范围随分数变化。

**逐项试算、快速试算、目标反推** 使用校宝的课程类别、成绩换算表和本地配置的学分。开启 **计入期末** 可把期末成绩一起考虑，关闭后只算平时。已锁定课程沿用当前成绩，已固定的单项分数始终保留，排除的项目不计入。

| 想知道什么 | 在哪里操作 |
| --- | --- |
| 每项拿不同分数，GPA 会是多少？ | **逐项试算** 中展开课程，按任务原满分输入。未填的参考类别均分，缺少均分时参考课程总评。**批量预估** 可以分别设置平时和期末的得分率，留空的一组保持不变。 |
| 如果都得 90%，哪门课再提高一点最值得？ | **快速试算**可一键比较 80% 到 100%，也能单独调每门课的平时和期末得分率。点灯泡旁的建议能查看一门课提档的影响。按百分制填写，满分 10 分预计拿 9 分就填 90。 |
| 目标 GPA 已确定，期末要考多少？ | **目标反推**按各科可达档位给出一组方案，优先降低最高的得分要求。点课程查看每项原始分数、精确得分率和权重，可为该科预设平时得分率。期末目标向上取整。 |

在 **目标反推** 点 **用这套分数试算**，就能到快速试算微调。点 **带入逐项试算** 后才会把百分比换算为各项原始分数，替换可调项的预估。可以撤销，也可以用 **保存与对比** 保存。输入目标 GPA 时，停顿约 150 毫秒后会重新计算，按回车或移开焦点可立即计算。快速试算的临时输入在同一窗口内切换页面时会保留。切换账号、学期或关闭窗口前，请先保存需要的方案。

**逐项试算** 的可调整范围和策略只影响该页的提分建议。若要在三种试算中都保留某一分数，请固定该项。

**想知道一次失手后怎么补救**，展开课程，满分 10 分的测验预计拿 7 分就填 7。手填的分数会自动固定。选择「指定 GPA」填入目标，或选「提升 GPA」填入相对当前 GPA 的增量。想只靠作业补救，可以开启「计入期末」并将可调整范围设为「仅平时」。期末按预估计入，建议只改平时项目。

- **尽量少改几项** 优先减少要改变的项目数。**分摊提分压力** 会尽量降低单项需要提高的得分率。两者均从当前预估往上算。
- **测算最低要求** 从零起算可调项，允许低于预估。分数是一起满足目标的一组参考值。老师只给整分时，建议向上取整。
- **只看各科底线** 可以单独指定课程总评至少达到多少。**更多设置** 可保护各科当前绩点档位。点 **课程学分** 可填写实际学分，**总评试算** 可直接输入各科预计总评。
- **采用建议** 将建议填回同一份试算。**保存与对比** 可命名保存不同预估，用最新已发布成绩、当前学分和相同的学期或累计口径重算。模拟项目在学校正式布置后请手动移除，以免重复计算。

**理论满绩** 按每门课的最高绩点和学分加权，学分未填时暂按 1 计算。**可达上限** 保留已出分、已固定及范围外的分数，只将可调整的项目设为满分。达不到目标时可展开原因查看各科的限制。

同类项目按得分率等权计算，未出分且没有模拟或待评项目的类别不计入分母。期中期末合并且已有期中成绩时，默认期末占该类别的一半。可在课程内修改期末比例和已计分次数、调整类别、排除项目及模拟未来任务。归档或无法按类别复现总评的课程沿用已公布的绩点。试算不会写入校宝。详见 [GPA 规划用途和验收](GPA_WORKFLOW.md)。

打开 **课程成绩 → 任务影响**，点对应的校宝类别添加任务，再逐项填写得分和满分。试算显示受影响类别的分数、课程总评和绩点变化。需要时可以补填已有计分项数做假设。单科试算使用学校的类别权重和换算区间，多科 GPA 试算仍需按校方记录填写学分。计算方式见 [GPA 分析方案](GPA_PLAN.md)。

点 **成绩 → 同步学期成绩** 可刷新课程总评和任务分数。若作业或课表正在同步，点击一次即可排队，当前请求结束后会优先同步成绩。按钮会依次显示读取各科成绩、读取任务分数和匹配计分类别的进度。若有问题，可从 **成绩工具 → 复制成绩同步诊断** 复制版本、日期、数量和错误信息。

也可以从 **成绩工具 → 导入成绩 CSV** 预览导入。文件须为 UTF-8，可以使用以下列名和格式。科目和项目必填，得分与等级至少填写一项，满分用来计算比例。日期和学校项目 ID 用于核对范围和重复记录。

```csv
科目,项目,类别,日期,得分,满分,项目ID,等级
数学,单元测验,测验,2026-11-10,18,20,,
```

预览会标出新增、补齐、重复、冲突和超出学期范围的记录。学校已公布的有效分数优先。尚未确认学校学期时，导入记录保存在离线学期。之后可从 **成绩工具 → 查看离线成绩** 找到。

用 **课程学分** 补齐参与 GPA 的课程。没有校宝课程换算表时可以在 **GPA 换算表** 填入规则。已有成绩单 GPA 可从 **成绩工具 → 录入成绩单 GPA** 登记。多科提分试算可添加不同课程、类别和满分的项目，并保存预计分数、满分上限及目标条件。

独立计划器 Fieldnotes 的源码与使用方式见 [PlannerWidget](PlannerWidget/README.md)。

## 源码

- `Desktop/` 是 Mac 界面。
- `backend/` 负责同步、课表、附件与报告。
- `scripts/` 负责安装与构建。组件见[第三方说明](scripts/THIRD_PARTY.md)。
- `tests/` 是离线测试。已有 Python 3.13 的开发环境可运行 `python3 -B -m unittest discover -s tests`。


## AI homework assistant

In **Settings → AI Assistant**, choose Gemini or an OpenAI-compatible service. Check the provider’s pricing and privacy terms before use. Store your key in macOS Keychain and keep it private.

Deadline reminders default to 24 hours before the due date. Allow notifications in macOS System Settings and enable reminders in the app. Scheduled notifications may appear while the app is closed; new or changed deadlines require the app to run and sync. Delivery depends on macOS notification settings and Focus.

Click a reminder or **AI Assistant**, select the assignment and necessary files, and click **Generate**. This sends the assignment text, any extra requirements and selected file contents to your chosen provider. Review the draft in the app’s Markdown reader before submitting.

Use the arrows to order files. Multi-file drafts start with a linked table of contents. Select **Keep this prompt for future conversations** to reuse an editable prompt from **Saved prompts** on this account.

For one hour after each new answer, choose **Revise answer** in history. A revision sends the teacher’s instructions, filenames, selected answer and recent requests from that branch to the chosen provider. It saves a separate version and leaves the original files on your Mac. Expiry removes the conversation context. Answer files and saved prompts remain available.

In the assignment’s **Submission** section, enter up to 1,000 characters under **My answer · Schoolis**, add files, or do both. If you already submitted from a phone, choose **Refresh submission** to see the saved text and files. **Submitted on Schoolis** keeps all existing files selected without downloading them. Uncheck a file to omit it, add new files, then choose **Review resubmission** and verify the final list. Only new files are uploaded. If Schoolis reports a change or the save cannot be confirmed, refresh and review the result before trying again.

Answers are saved as Markdown drafts in the app data directory under **AI Homework/**. Open **Answer history** and press **⌘F** to search titles, subjects and answer text on this Mac. Filter by subject or use **Answers for this assignment** when the current assignment has saved answers with the same subject and title. Versions are numbered by file modification time, newest shown first. Use **Export…** or **Show in Finder**, and review before submitting yourself. Missing information is identified instead of invented. Cancel stops the request; errors and incomplete responses do not save an answer file.

## Appearance

Open **Settings → Appearance** to choose your theme and Dock icon. A theme selects its matching icon, which you can change separately. The app restores your chosen Dock icon on launch. Finder uses the bundled icon so theme changes leave the signed app and widget extension intact.

**Little Otter**, **Fossil Cove** and **Ocean White** use light colors. **Classic Jade** follows system appearance. New installations start with the Little Otter theme and the Notebook Otter Dock icon. **Pixel Otter** and **Pixel Anomalocaris** share the **Icon background** setting. Turn it off for transparent artwork. All artwork is bundled locally.
