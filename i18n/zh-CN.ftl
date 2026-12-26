# 简体中文。键和变量必须与 en.ftl 相同。
# 语法：见本文件夹中的 README.md。

## 帮助页面 (F10 / Ctrl+H)

help-text =
    Ctrl+S          保存（未命名：选择文件夹并输入名称）
    Alt+S           加密保存：文件名加上 .age；1 = 我的密钥，
                    2 = 密码（也可在两者之间切换）
    Alt+K           加密密钥：1 = 备份（用密码保护），
                    2 = 恢复，3 = 所在位置（复制路径）
    Alt+P           复制路径：1 = 文件的完整路径，2 = 所在文件夹
    Ctrl+O          打开文件：用方向键浏览，Enter 打开，Backspace
                    返回上级，输入文字可筛选（有未保存的更改时会先询问）
    Ctrl+Z          撤销（输入时一次撤销一个词）
    Ctrl+Y          重做
    Ctrl+Q          退出。有未保存的更改时会询问：S（或 Y）先保存，
                    D 放弃更改，Esc 取消；Ctrl+O 也会这样询问
    Ctrl+G          跳转到行
    方向键          移动光标（↑/↓ 按屏幕行移动，保持列位置）
    PgUp / PgDn     向上 / 向下翻一屏
    Home / End      行首 / 行尾
    Ctrl+Home / End 文档开头 / 结尾
    Ctrl+Shift+Home 从光标选择到文档开头（Ctrl+Shift+End：到结尾）；
                    没有这些键时：先按 Ctrl+K，再按 Ctrl+Home 或 Ctrl+End
    Ctrl+← / →      上一个 / 下一个词（也可用 Alt+B / Alt+F）
    Alt+M           行的中间
    F8 / Ctrl+K     标记起点 / 取消标记
    Ctrl+B          列选择（也可用 Alt+Shift+方向键）：方向键扩大选区；
                    输入、Ctrl+V、退格和 Delete 作用于每一行；Ctrl+C 复制，
                    Esc 结束
    Ctrl+C          复制从标记到光标的内容（无标记：当前词）
    Ctrl+V          粘贴
    编码            Windows-1252 或 UTF-16 的文件按原编码打开和保存（显示在状态栏中）；若有字符无法保存，保存时会询问是否改为以 UTF-8 保存
    Ctrl+X          剪切从标记到光标的内容
    退格 / Delete   删除所选内容（无选择时：一个字符）
    Alt+W           复制当前或下一个词
    Alt+L           复制当前行
    Alt+↑ / ↓       复制上一行 / 下一行
    Ctrl+D          复制本行到下方（或所选各行）
    Ctrl+E          删除本行（或所选各行）
    Ctrl+F          查找（高亮匹配项，忽略大小写和重音）
    Ctrl+R          查找并替换（Tab 切换输入框，Enter 替换并跳到
                    下一个，Ctrl+A 全部替换，可一步撤销）
    Ctrl+L          切换只读模式
    F10 / Ctrl+H    本帮助

    鼠标            单击移动光标，拖动选择，双击选择一个词，
                    滚轮滚动。在文件浏览器中，单击选择，再次单击
                    打开。按住 Shift 可使用终端自带的选择，
                    或用 --no-mouse 启动。

    按 Esc 关闭本帮助
help-close-hint = ↑↓ PgUp/PgDn 滚动  Tab 语言  Esc 关闭
help-language = 语言：{ $name } — 按 Tab 切换
language-save-failed = 已切换语言，但无法保存：{ $error }
settings-no-folder = 没有设置文件夹（未设置 HOME）

## 状态栏

status-untitled = [未命名]
status-read-only-tag = [只读]
status-encrypted-tag = [已加密]
status-encoding-tag = [{ $encoding }]
status-help-hint = F10/Ctrl+H 帮助
status-mark = -- 标记 --  Ctrl+C 复制  F8/Ctrl+K 取消
status-block = -- 列选择 --  在每一行输入  Ctrl+C 复制  Esc 取消

## 询问。按 y 表示“是”。

confirm-quit = 有未保存的更改。退出前保存吗？S 保存，D 放弃，Esc 取消
confirm-discard = 有未保存的更改。打开前保存吗？S 保存，D 放弃，Esc 取消
tab-new = 新建标签页 (Ctrl+T)
tab-open = 打开… (Ctrl+O)
tab-save = 保存 (Ctrl+S)
tab-undo = 撤销 (Ctrl+Z)
tab-redo = 重做 (Ctrl+Y)
tab-close = 关闭标签页 (Ctrl+W)
confirm-overwrite = { $file } 已存在。要覆盖吗？(y/n)
save-utf8-question = 此文件以 { $encoding } 保存，无法容纳“{ $char }”。改为以 UTF-8 保存吗？之后其他程序会按 UTF-8 读取它。
save-utf8-question-console = { $encoding } 无法容纳“{ $char }”。改为以 UTF-8 保存文件吗？(y/n)
button-yes = 是
button-no = 否
button-cancel = 取消
button-discard = 放弃
button-save = 保存
save-changes-title = { $file } 有未保存的更改
save-changes-question = 关闭前要保存吗？

## 输入提示和查找栏

goto-prompt = 跳转到行：
find-label = 查找：
replace-label = 替换为：
find-no-matches = 无匹配项
find-hint = [Enter 下一个，Esc 取消]
replace-hint = [Tab 切换，Enter 替换并下一个，Ctrl+A 全部，Esc 取消]
replace-none = 没有可替换的匹配项
replaced-count = 已替换：{ $count }
find-previous = 上一个匹配 (Shift+Enter)
find-next = 下一个匹配 (Enter)
replace-one = 替换
replace-all = 全部替换 (Ctrl+A)
tab-search-label = 在所有标签页中查找
tab-search-find = 查找 (Enter)
tab-search-summary = 匹配项：{ $count } · 标签页：{ $tabs } / { $total }
tab-search-summary-more = 前 { $count } 个匹配项 · 标签页：{ $tabs } / { $total }
find-all-tabs = 所有标签页
goto-range = 第 1 到 { $last } 行
goto-tab-prompt = 转到标签页：
goto-tab-range = 标签页 1 到 { $last }

## 文件

saved = 已保存
saved-as = 已另存为 { $file }
save-failed = 保存失败：{ $error }
not-saved = 未保存
opened = 已打开 { $file }
new-file = 新文件 { $file }
kept-current-file = 保留当前文件
is-folder = { $name } 是一个文件夹
open-not-text = 无法打开 { $file }：它不是文本文件（含有二进制数据）
crypt-no-key = { $path } 没有密钥
crypt-no-key-place = 没有可存放密钥的设置文件夹
crypt-wrong-key = 它是用另一个密钥加密的
crypt-bad-key = 密钥文件 { $path } 中没有可用的密钥
crypt-damaged = 加密文件已损坏
crypt-not-utf8 = 解密后的文本不是 UTF-8
crypt-unsupported = 此版本的 aued 无法打开加密文件
key-created = 已加密保存为 { $file }。新密钥已创建于 { $path }：请保留一份副本，没有它就无法打开此文件
crypt-needs-password = 需要它的密码
crypt-wrong-password = 密码错误
encrypt-choice = 加密 { $file } 使用：1 = 我的密钥，2 = 密码（Esc 取消）
password-open = { $file } 的密码：
password-new = { $file } 的新密码（如果忘记，文件将无法打开）：
password-again = 请再输入一次相同的密码：
password-empty = 请先输入密码。
password-mismatch = 两次输入的密码不一致，请重新开始。
password-wrong = 密码错误，请重试。
password-wrong-kept = 密码错误。直接输入可替换，按退格可修改结尾。
saved-with-password = 已用密码加密保存 { $file }
saved-encrypted-plain-left = 已加密保存为 { $file }；{ $plain } 仍在磁盘上，未加密
not-opened = 未打开
encrypt-title = 加密 { $file }
encrypt-how = 以后用你的密钥（保存在 key.txt 中）或你输入的密码打开它。
encrypt-with-key = 我的密钥
encrypt-with-password = 密码
password-title-new = { $file } 的新密码
password-title-open = { $file } 的密码
password-label = 密码
password-label-again = 再次输入相同的密码
password-lost-warning = 如果忘记密码，文件将无法打开。较长的密码（五六个词）最安全。
password-no-match = 两次输入的密码不一致
password-show = 显示密码
password-hide = 隐藏密码
password-strong = 强
password-fair = 尚可
password-weak-short = 弱：太短（至少 10 个字符）
password-weak-common = 弱：最常用的密码之一
password-weak-predictable = 弱：重复或连续的字符太多
password-weak-simple = 弱：加长密码或混合多种字符
password-weak-ask = 此密码较弱，多次尝试就可能被猜中。仍要使用吗？
password-weak-ask-console = { $reason }。可能被猜中：仍要使用吗？(y/n)
open-failed = 无法打开 { $file }：{ $error }
picker-read-failed = 无法读取文档：{ $error }
picker-new-name = 未命名.txt
opened-read-only = 已以只读方式打开 { $file }：发送它的应用不允许修改。“另存为…”可保存一份副本。
received-text = 已收到文本
other-session-title = aued 已在另一个会话中打开
other-session-text = 它已在另一个会话或另一个屏幕上打开，带有其标签页和未保存的更改。“将标签页带到这里”会在那边关闭它（保留其更改），并在这里打开这些标签页。
other-session-bring = 将标签页带到这里
other-session-another = 在这里另开一个
other-session-closing = 正在关闭另一个会话中的 aued…
other-session-refused = 另一个 aued 无法关闭：它有无法保留的更改。请在那边关闭它。
other-session-no-answer = 另一个 aued 没有响应。请在那边关闭它，或在这里另开一个。
quit-request-refused = 另一个会话请求关闭 aued，但这里有些更改无法保留。请保存或关闭它们，然后再试一次。
menu-where = 第 { $line } 行 · { $text }
menu-where-line = 第 { $line } 行

## 编辑

read-only-hint = 只读 — 按 Ctrl+L 解锁
read-only-on = 只读模式
read-only-off = 已允许编辑
nothing-to-undo = 没有可撤销的操作
nothing-to-redo = 没有可重做的操作

## 复制

nothing-marked = 未标记任何内容（按 F8/Ctrl+K 标记）
copied = 已复制
copied-word = 已复制词
copied-word-is = 已复制词：{ $word }
copied-line = 已复制行
copied-previous-line = 已复制上一行
copied-next-line = 已复制下一行
no-word = 没有可复制的词
no-previous-line = 没有上一行
no-next-line = 没有下一行
copied-aued-only = { $label }（仅在 aued 内）— 请安装 wl-clipboard 或 xclip
copy-osc52-failed = { $label }（OSC 52 失败：{ $error }）

## 文件浏览器

browser-title-open = 打开 — { $dir }
browser-title-save = 保存到 — { $dir }
browser-title-save-encrypted = 加密保存到 — { $dir }
browser-hint-open = ↑↓ 移动  Enter 打开  Backspace 上级  输入以筛选  Esc 取消
browser-hint-save = 输入名称  ↑↓ 移动  Enter 保存/打开文件夹  Backspace 上级  Esc 取消
browser-new-file = 新文件：{ $name }
browser-save-here = 在此保存为：{ $name }
browser-go-to = 转到：{ $path }
browser-save-as = 另存为：{ $path }
browser-open-path = 打开：{ $path }
browser-empty = （空文件夹）
folder-open-failed = 无法打开文件夹 { $dir }：{ $error }
no-such-folder = 文件夹不存在：{ $path }

## 命令行

cli-unknown-lang = 未知语言 "{ $lang }"（请使用 en、es 或 zh-CN）
cli-missing-lang = --lang 需要指定语言：en、es 或 zh-CN

## 应用：帮助 (F10 / Ctrl+H) 和菜单。help-text-app 中每行是一个条目：
## 按键，两个或更多空格，然后是说明。

help-title = 帮助
help-language-label = 语言
help-text-app =
    Ctrl+T          新建标签页
    Ctrl+O          在标签页中打开文件：输入文字筛选，Enter 打开，Backspace 返回上级
    Ctrl+W          关闭标签页（有未保存的更改时会询问）
    Ctrl+Tab        下一个标签页（Ctrl+Shift+Tab：上一个）；拖动标签页可移动它
    Ctrl+1…8        转到第 1 到 8 个标签页（Ctrl+9：最后一个）；右键点击标签页的菜单也可转到第一个、最后一个或指定编号的标签页
    Ctrl+\          在右侧新建一个视图，最多 5 列（手机上：拆分为两个，再按一次恢复为一个）；“视图 ▸ 向下拆分”可在一列中叠放最多 3 个，“取消拆分”把所有标签页合回一个视图；每个视图有自己的标签页（同一文件在两个视图中是同一个文档，各有自己的光标；在一个视图中关闭不影响另一个）；标签页的右键菜单可在下一个视图中打开；F6 / Shift+F6 或单击切换到下一个或上一个视图，拖动它们之间的分隔线可调整大小；标签页的菜单可将其移动（移动到…）或同时显示（克隆到…）到另一个视图（按位置命名，如“左侧视图”）或新视图，把标签页拖到另一个视图上即可移动过去
    Ctrl+S          保存（未命名：选择文件夹并输入名称）
    Ctrl+Shift+S    另存为
    Ctrl+Z          撤销（输入时一次撤销一个词）
    Ctrl+Y          重做
    Ctrl+G          跳转到行
    Ctrl++ / Ctrl+-  放大 / 缩小此标签页的文字（也可 Ctrl+=；Ctrl+0：恢复默认；也可 Ctrl+滚轮）
    Ctrl+F          查找（高亮匹配项，忽略大小写和重音）
    Ctrl+Shift+F    在所有标签页中查找（也可用“搜索 ▸ 在所有标签页中查找…”或查找栏中的“所有标签页”）：查找选中的文字，或输入后按 Enter；匹配项按文件列出，单击或用 ↑/↓ 和 Enter 跳转，F4 / Shift+F4 到下一个 / 上一个；在列表中按 Esc 关闭
    Ctrl+R          查找和替换（Tab 切换输入框，Enter 替换并继续，Ctrl+A 全部替换）
    方向键          移动光标（↑/↓ 保持列位置）
    PgUp / PgDn     向上 / 向下移动一屏
    Home / End      行首 / 行尾
    Ctrl+Home / End  文档开头 / 结尾
    Ctrl+← / →      上一个 / 下一个词（也可用 Alt+B / Alt+F）
    Alt+M           行的中间
    Alt+Z           开启或关闭自动换行（关闭时长行可横向滚动：Shift+滚轮或用手指）
    F8 / Ctrl+K     标记起点 / 取消标记
    Ctrl+B          列选择（也可用 Alt+Shift+方向键，或按住 Alt 用鼠标拖动）：方向键扩大选区；输入、Ctrl+V、退格和 Delete 作用于每一行；Ctrl+C / Ctrl+X 复制或剪切；Esc 结束
    Ctrl+C          复制从标记（或选中内容）到光标的文本；都没有时复制光标处的词
    Ctrl+V          粘贴
    编码            Windows-1252 或 UTF-16 的文件按原编码打开和保存（显示在状态栏中）；“文件 ▸ 以 UTF-8 保存”可以改为 UTF-8，若有字符无法保存，保存前会先询问
    图片            剪贴板中有截图时按 Ctrl+V，或“编辑 ▸ 插入图片…”：图片保存在文件旁边的文件夹中（notes.txt 对应 notes.images），并显示在它那一行 ![](notes.images/…) 的下方；加密文件中的图片也会以同样方式加密（shot.png.age）
    复制图片        右键点击图片（或它那一行），或“编辑 ▸ 复制图片”：把图片本身放到剪贴板，可粘贴到其他程序；“图片另存为…”把它写入单独的文件；加密文件中的图片会先解密
    导出            “文件 ▸ 导出为 HTML…”：一个包含文字及其图片的文件，便于分享或保存；用浏览器打开，再“打印 ▸ 另存为 PDF”即可得到 PDF
    Ctrl+X          剪切所选内容（或从标记到光标）
    Ctrl+A          全选
    Ctrl+Shift+Home / End  从光标选择到文档开头 / 结尾（也在“编辑”菜单和右键菜单中）
    Alt+W           复制当前或下一个词
    Alt+L           复制当前行
    Alt+↑ / ↓       复制上一行 / 下一行
    Ctrl+D          复制本行（或所选各行）到下方
    Ctrl+E          删除本行（或所选各行）
    Ctrl+L          为此标签页开启或关闭只读
    F10 / Ctrl+H    本帮助
    Menu / Shift+F10  右键菜单，显示在光标处（“复制词”复制光标处的词）
    Alt+P           路径：复制文件的完整路径或所在文件夹的路径，或打开所在文件夹（也在 文件 ▸ 路径 和标签页的右键菜单中）
    Ctrl+Q          退出（有未保存的更改时会询问）
    F11             开启或关闭全屏；“窗口”菜单还可以最大化、放大、缩小窗口或使其适合屏幕
    “视图”菜单      行号：显示或隐藏；高亮所选文本的其他匹配：所选文本（一行内、至少 2 个字符，不区分大小写和重音）出现的其他位置会以浅色背景标出，并在滚动条上做标记；键盘建议（手机）：键盘会建议和更正词语、检查拼写和语法，并可语音输入；关闭后不改动输入的内容；点按时显示键盘（手机）：关闭后点按只移动光标，用 ⌨ 或长按调出键盘；按键栏：手机键盘上方的 Esc、Ctrl、Alt、Shift、方向键等（点按 Ctrl、Alt 或 Shift 作用于下一个键，长按保持开启；⌨ 隐藏或显示键盘）；编辑面板：用手指移动、选择和编辑的按钮；键盘空间：通过远程桌面使用手机键盘时在底部留出空间；系统文件对话框（桌面）：打开和另存为使用系统自带的对话框；关闭后使用应用自己的文件浏览器；启动时重新打开文件：下次启动时在各视图中重新打开其文件（关闭后，视图及其大小仍会恢复）
    鼠标            单击移动光标，拖动选择，双击选择一个词，滚轮滚动；中键单击关闭标签页；右键单击（触摸屏上长按）显示撤销、剪切、复制、粘贴…
context-show-keyboard = 显示键盘
context-hide-keyboard = 隐藏键盘
context-undo = 撤销
context-redo = 重做
context-cut = 剪切
context-copy = 复制
context-paste = 粘贴
context-select-all = 全选
context-select-word = 选择词
context-select-line = 选择行
context-select-to-start = 选择到开头
context-select-to-end = 选择到末尾
menu-insert-image = 插入图片…
dialog-image-title = 插入图片
image-added = 已添加图片
image-not-a-file = 图片需要文档以文件形式保存在本设备上，才能放进它旁边的文件夹。
image-save-first = 请先保存文档：它的图片会放在旁边的文件夹中。
image-not-supported = { $file } 不是 PNG、JPEG、GIF、WebP 或 BMP 图片。
image-failed = 无法添加图片：{ $error }
context-copy-image = 复制图片
context-save-image = 图片另存为…
dialog-save-image-title = 图片另存为
image-copied = 已复制图片
image-not-copied = 剪贴板未能接收图片
image-copy-failed = 无法复制图片：{ $error }
image-not-encrypted = 保存的图片未加密：任何拿到 { $file } 的人都能看到它。仍要保存吗？
image-saving = 正在保存 { $file }…
image-saved = 图片已保存到 { $file }
image-not-saved = 未保存图片
image-save-failed = 无法保存图片：{ $error }
dialog-export-title = 导出为 HTML
export-not-encrypted = 导出的文件未加密：任何拿到 { $file } 的人都能阅读它并看到其中的图片。仍要导出吗？
exporting = 正在导出 { $file }…
exported = 已导出到 { $file }。用浏览器打开它；“打印 ▸ 另存为 PDF”即可得到 PDF。
not-exported = 未导出
export-failed = 无法导出：{ $error }
context-column-select = 列选择
context-copy-line-number = 复制行号
copied-line-number = 已复制行号 { $number }
context-copy-line-at = 复制第几行…
copy-line-prompt = 复制行：
copied-line-at = 已复制第 { $number } 行
context-duplicate-line = 向下复制本行
context-delete-line = 删除本行
scroll-line = 第 { $line } 行，共 { $total } 行
cut-done = 已剪切
menu-group-file = 文件
menu-group-edit = 编辑
menu-group-search = 搜索
menu-group-view = 视图
menu-group-window = 窗口
menu-group-help = 帮助
menu-new-tab = 新建标签页
menu-open = 打开…
menu-open-recent = 打开最近的文件
menu-open-files = 打开的文件…
menu-save = 保存
menu-save-as = 另存为…
menu-save-encrypted = 加密保存…
menu-save-utf8 = 以 UTF-8 保存
encoding-now-utf8 = { $file } 现在以 UTF-8 保存
menu-export-html = 导出为 HTML…
menu-key = 加密密钥
menu-key-back-up = 备份密钥…
menu-key-restore = 恢复密钥…
menu-key-where = 我的密钥在哪里？
key-created-title = 已创建你的加密密钥
key-created-text = 它位于 { $path }。没有它，用它加密的文件将无法打开，格式化后或在其他电脑上也一样。现在保存一份用密码保护的备份吗？
key-created-later = 以后
key-created-back-up = 立即备份…
dialog-key-backup-title = 备份密钥
dialog-key-restore-title = 恢复密钥
key-none-yet = 还没有密钥：第一次用“我的密钥”保存文件时会创建。
key-backed-up = 密钥已备份到 { $file }。请把它和它的密码保存在这台电脑以外的地方。
key-restored = 密钥已恢复：用它加密的文件又能打开了。
key-same = 这已经是你的密钥。
key-replace-question = 你已有另一个密钥，用它加密的文件仍需要它。要替换吗？当前密钥会保存为旁边的 key-old.txt。
key-replaced = 密钥已恢复。之前的密钥已保存为 { $file }。
key-not-a-key = { $file } 不是密钥，也不是密钥备份。
key-not-restored = 未恢复密钥。
key-restore-failed = 无法恢复密钥：{ $error }
key-choice = 加密密钥：1 = 备份，2 = 恢复，3 = 所在位置（Esc 取消）
key-backup-now = 已在 { $path } 创建新密钥。没有它就无法打开加密文件。现在备份吗？(y/n)
key-replace-question-console = 你已有另一个密钥，用它加密的文件仍需要它。要替换吗？当前密钥会保存为 key-old.txt。(y/n)
key-where-console = 你的密钥是 { $path }
key-where-none-console = 还没有密钥。第一次用“我的密钥”保存文件时会在这里创建：{ $path }
password-key-backup = 密钥备份 { $file } 的密码（恢复时需要）：
browser-title-key-backup = 将密钥备份到 — { $dir }
browser-title-key-restore = 从此处恢复密钥 — { $dir }
key-where-title = 你的加密密钥
key-where-none = 还没有密钥。第一次用“我的密钥”保存文件时会在这里创建：
key-where-copy = 复制路径
menu-settings-folder = 设置文件夹…
settings-folder-title = 设置文件夹
settings-folder-text = 你的设置、加密密钥（key.txt）和未保存的更改（unsaved）都保存在这里。要换到另一台电脑，请在两台电脑上都退出 aued，然后把整个文件夹复制到另一台电脑的相同位置。它包含你的密钥：请妥善保管副本。
settings-folder-open = 打开文件夹
settings-folder-failed = 无法打开文件夹：{ $error }
menu-path = 路径
path-copy-full = 复制完整路径
path-copy-folder = 复制文件夹路径
path-open-folder = 打开所在文件夹
path-copied = 已复制：{ $path }
path-not-saved = 此标签页尚未保存
path-choice = 复制路径：1 = 完整路径，2 = 文件夹（Esc 取消）
path-not-saved-console = 此文件尚未保存
menu-close-tab = 关闭标签页
recent-none = 还没有最近的文件。
recent-missing = { $file } 已不存在，已从列表中移除。
open-files-title = 打开的文件
open-files-filter = 按名称、文件夹或编号筛选
open-files-none = 没有匹配的标签页
tab-menu-close = 关闭
tab-menu-close-others = 关闭其他
tab-menu-close-right = 关闭右侧标签页
tab-menu-close-left = 关闭左侧标签页
tab-menu-move-start = 移到开头
tab-menu-move-end = 移到末尾
tab-menu-first = 第一个标签页
tab-menu-last = 最后一个标签页
tab-menu-goto = 转到标签页…
tab-menu-other-view = 在另一个视图中打开
tab-menu-move-to = 移动到…
tab-menu-clone-to = 克隆到…
group-choice-move = 移动到
group-choice-clone = 克隆到
group-choice-view = { $side }：{ $name }
group-choice-view-numbered = { $side } { $number }：{ $name }
group-side-left = 左侧视图
group-side-right = 右侧视图
group-side-above = 上方视图
group-side-below = 下方视图
group-choice-right = 右侧新视图
group-choice-below = 下方新视图
tab-menu-rename = 重命名…
rename-title = 重命名
rename-label = 名称
renamed = 已重命名为 { $name }
rename-exists = { $name } 已存在
rename-invalid = 名称不能为空，也不能包含 / 或 \
rename-failed = 无法重命名：{ $error }
menu-zoom-in = 放大
menu-zoom-out = 缩小
menu-zoom-reset = 重置缩放（{ $percent }%）
zoom-level = 缩放 { $percent }%
menu-zoom-default = 新标签页使用此缩放
zoom-default-set = 新标签页将以 { $percent }% 打开
zoom-indicator-tip = 此标签页的缩放；点击可重置
menu-word-wrap = 自动换行
menu-line-highlight = 高亮当前行
menu-selection-matches = 高亮所选文本的其他匹配
menu-line-numbers = 行号
menu-split-right = 向右拆分
menu-split-down = 向下拆分
menu-unsplit = 取消拆分
menu-other-view = 下一个视图
menu-theme = 主题
menu-language = 语言
theme-system = 跟随系统
theme-light = 浅色
theme-dark = 深色
menu-edit-panel = 编辑面板
menu-key-bar = 按键栏
menu-system-file-dialogs = 系统文件对话框
menu-reopen-files = 启动时重新打开文件
reopen-failed = 无法重新打开上次会话中的 { $count } 个文件
menu-keep-unsaved = 保留未保存的更改
unsaved-restored = 上次未保存的更改已恢复（{ $count } 个标签页）
unsaved-report-title = 从上次恢复
unsaved-not-found = 找不到（其文本在一个未命名标签页中）：
unsaved-changed = 之后在磁盘上被更改（保存将覆盖该更改）：
unsaved-password = 曾有密码（其文本在一个未命名标签页中；请重新保存）：
unsaved-lost = 无法恢复（没有密钥，或已损坏）：
unsaved-failed = 无法打开：
unsaved-keep-failed = 无法保留未保存的更改：{ $error }
unsaved-open-failed = 无法保留未保存的更改：{ $error }
unsaved-off-question = 将不再保留未保存的更改，现在保留的也会被删除。退出时会再次逐个询问未保存的标签页。要关闭吗？
dialog-open-title = 打开
dialog-save-title = 另存为
dialog-save-encrypted-title = 加密保存
dialog-all-files = 所有文件
menu-keyboard-on-tap = 点按时显示键盘
menu-keyboard-suggestions = 键盘建议
keybar-esc = Esc
keybar-ctrl = Ctrl
keybar-alt = Alt
keybar-shift = Shift
keybar-home = Home
keybar-end = End
keybar-pgup = PgUp
keybar-pgdn = PgDn
keybar-up = 上
keybar-down = 下
keybar-left = 左
keybar-right = 右
keybar-keyboard = 显示或隐藏键盘
menu-keyboard-space = 键盘空间…
keyboard-space-title = 键盘空间
keyboard-space-off = 关闭
keyboard-space-percent = 窗口的 { $percent }%
keyboard-space-band = 键盘空间 — 点击隐藏
panel-move = 移动
panel-select = 选择
panel-edit = 编辑
panel-left = 左
panel-right = 右
panel-up = 上
panel-down = 下
panel-word-left = 上一个词
panel-word-right = 下一个词
panel-page-up = 上一页
panel-page-down = 下一页
panel-line-start = 行首
panel-line-middle = 行中
panel-line-end = 行尾
panel-goto = 跳到行
panel-document-start = 文档开头
panel-document-end = 文档末尾
panel-mark = 标记起点
panel-copy-word = 复制词
panel-copy-line = 复制行
panel-copy-previous-line = 复制上一行
panel-copy-next-line = 复制下一行
panel-delete = 向后删除
menu-find = 查找
menu-find-tabs = 在所有标签页中查找…
menu-replace = 替换
menu-goto = 跳转到行
menu-read-only = 只读
menu-help = 帮助
menu-quit = 退出
menu-about = 关于 aued
about-title = aued — Aurlen Editor
about-version = 版本 { $version }
about-description = 一个简单而轻量的文本编辑器。
about-copyright = Copyright 2026 Enrique Israel Aguilar Avila
about-license = 依据 Apache 许可证 2.0 版授权。
about-copy-link = 复制链接
about-link-copied = 已复制链接
about-licenses = 许可证
menu-maximized = 最大化
menu-full-screen = 全屏 (F11)
menu-larger = 放大窗口
menu-smaller = 缩小窗口
menu-fit-screen = 窗口适合屏幕
menu-center-window = 窗口居中
menu-move-window = 移动窗口…
move-title = 移动窗口
move-up = 上
move-down = 下
move-left = 左
move-right = 右
move-center = 居中
move-done = 完成

## Android：共享存储中的文件

storage-access-question = 要在自己的文件夹之外打开和保存文件，aued 需要"所有文件访问权限"。在下一个页面中允许吗？
storage-app-folder-only = 没有"所有文件访问权限"，只显示 aued 自己的文件夹
