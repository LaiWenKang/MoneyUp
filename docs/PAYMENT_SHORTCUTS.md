# 付款后少打字 · Payment shortcuts

MoneyUp 0.7.5 已有「用文字记账」快捷指令操作。设置自动化需要在自己的 iPhone 上操作。每次都先核对草稿，再点一次保存。只想试用时，用虚构内容，退出并清除草稿即可。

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

In Shortcuts, add **Text** containing the fictional phrase `coffee 4.50` followed by **MoneyUp → Log with words**. Feed the text to the action. Check that the draft reads 4.50, then discard the test without saving.

For Apple Pay, create a **Transaction** automation and select the card. Start with confirmation enabled. Use the actual merchant and amount variables when available, or **Ask for Input**. Never leave a sample amount in the live automation. A tap can precede settlement. Check for a successful charge, the right account and currency, and duplicates before tapping Save.

For a predictable purchase message or email, filter by sender and purchase text. Extract only the merchant and purchase amount. Keep full alerts, credentials, card numbers and verification codes out of the action. For DuitNow QR or e-wallet receipts, crop private details and use **Attach Photo or PDF** in Log. Check suggested values. MoneyUp cannot read another app’s push notifications.

[Apple · Transaction trigger](https://support.apple.com/guide/shortcuts/transaction-trigger-apd65c67538a/ios) · [Apple · Communication triggers](https://support.apple.com/guide/shortcuts/communication-triggers-apdd711f9dff/ios)
