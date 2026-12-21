# 付款后少打字 · Payment shortcuts

MoneyUp 0.7.5 已有「用文字记账」快捷指令操作。设置自动化需要在自己的 iPhone 上操作。每次都先核对草稿，再点一次保存。只想试用时，用虚构内容，退出并清除草稿即可。

## 银行 App 转账和 DuitNow QR

iPhone 可以在你离开银行 App 后提示记账。此触发器只知道你离开了 App，无法判断是否付款成功。操作全程不需要银行密码、验证码或通知访问权限。

1. 在「快捷指令」→「自动化」新建「App」自动化。选常用银行 App 和「已关闭」。先用运行前确认，避免每次切换 App 都直接打开记账页。
2. 新建空白自动化，添加「从菜单中选取」，提示写「刚才是哪类操作？」。给三个选项分别添加以下操作。

| 菜单选项 | 要添加的操作 |
| --- | --- |
| 扫码消费 | MoneyUp →「打开快速记账」→「快捷操作」选「选择收据」。选一张已裁掉敏感信息的成功回执。 |
| 自己账户间转账 | MoneyUp →「打开快速记账」→「快捷操作」选「转账」。核对转出和转入账户，填写金额。 |
| 跳过 | 用「停止此快捷指令」。只查余额、交易失败或还在处理中，都选这一项。 |

只建一条自动化。转给别人买东西通常属于支出。不要把转给自己的钱记成消费。没留截图时也可在 MoneyUp 里直接填写。没有新增任何自动保存操作。

MoneyUp 0.7.6 支持在本机识别部分 DuitNow QR 商家回执。识别到成功状态、商家标签和唯一一笔明确标注的 RM 或 MYR 金额时，可在同币种的支出表单预填。转账和个人二维码需要核对用途。标签或金额不清楚时手动核实。截图内容不能证明银行已经结算。

[Apple · App 触发器](https://support.apple.com/guide/shortcuts/setting-triggers-apde31e9638b/ios) · [Apple · 从菜单中选取](https://support.apple.com/guide/shortcuts/use-the-choose-from-menu-action-apdd7bf369da/ios)

## Apple Pay

1. 在「快捷指令」中新建一条快捷指令，添加「文本」，输入 `coffee 4.50`。再添加 MoneyUp 的「用文字记账」，把「文本」作为输入。运行后确认记账页显示 4.50，测试时不要保存。
2. 在「自动化」中新建「交易」触发器，选择实际付款的卡。先选择运行前确认。不同系统、卡片和地区可用的字段会有差别。
3. 如果系统提供商家和金额变量，按上面的格式组合成短句。缺少变量时，使用「请求输入」或手填。不要将示例金额写死在真实自动化里。
4. 感应刷卡不代表扣款成功。确认支付成功、账户、币种、分类、金额及是否已记过，才点保存。遇到退款、转账、撤销、预授权或外币交易，单独核对。

## 银行短信、邮件、DuitNow QR 和电子钱包

- 有固定格式的消费短信或邮件时，可在「快捷指令」里同时筛选发件人及关键词。只提取商家和消费金额。无法准确区分金额与余额时，改用手填。不要传入整条信息、完整卡号、密码或验证码。
- iPhone 上 MoneyUp 无法读取其他 App 的推送。对 DuitNow QR 或电子钱包付款，裁掉回执中的敏感信息后，在记账页选「添加照片或 PDF」，再核对识别结果。定期导入对账单时复查重复记录。
- 每周回顾和账单提醒可在「设置」里开启，提醒时间和通知权限由你控制。暂停 MoneyUp 的计划不会取消商家订阅。

## English quick start

For a Malaysian banking app, choose **App → Is Closed** in Shortcuts Automation, select your bank and start with confirmation before running. Add **Choose from Menu**. For purchases use **MoneyUp → Open Quick Log → Receipt** and pick your receipt. For movement between your own accounts use **Open Quick Log → Transfer**. Give the third option **Stop This Shortcut**. Switching apps can trigger the menu even after a balance check. No transaction details are passed by this trigger. Verify settlement, the currency and any duplicates before saving.

In Shortcuts, add **Text** containing the fictional phrase `coffee 4.50` followed by **MoneyUp → Log with words**. Feed the text to the action. Check that the draft reads 4.50, then discard the test without saving.

For Apple Pay, create a **Transaction** automation and select the card. Start with confirmation enabled. Use the actual merchant and amount variables when available, or **Ask for Input**. Never leave a sample amount in the live automation. A tap can precede settlement. Check for a successful charge, the right account and currency, and duplicates before tapping Save.

For a predictable purchase message or email, filter by sender and purchase text. Extract only the merchant and purchase amount. Keep full alerts, credentials, card numbers and verification codes out of the action. For DuitNow QR or e-wallet receipts, crop private details and use **Attach Photo or PDF** in Log. Check suggested values. MoneyUp cannot read another app’s push notifications.

[Apple · Transaction trigger](https://support.apple.com/guide/shortcuts/transaction-trigger-apd65c67538a/ios) · [Apple · Communication triggers](https://support.apple.com/guide/shortcuts/communication-triggers-apdd711f9dff/ios)
