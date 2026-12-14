# 报销记账

一个只保存在本机的 iOS 报销记账小软件。

## 功能

- 添加报销记录：金额、事项、类别、日期、备注
- 从相册导入付款截图
- 从文件导入图片或 PDF 发票
- 按未报销 / 已报销筛选和搜索
- 导出 PDF：报销明细表 + 图片附件页 + PDF 发票页
- 导出 CSV 表格，可用 Excel 打开
- 直接打印 PDF

## 没有 Mac 时编译未签名 IPA

1. 把本目录内容放到一个 GitHub 仓库根目录。
2. 打开仓库的 Actions 页面，运行 `Build unsigned IPA`。
3. 构建完成后下载 `ExpenseClaim-unsigned-ipa` 产物。
4. 解压得到 `ExpenseClaim-unsigned.ipa`，导入手机端签名工具签名安装。

公开仓库的 GitHub Actions macOS 构建通常免费；私有仓库会消耗 Actions 分钟数。

## 数据

记录和附件只保存在 App 的本机沙盒中，不联网、不上传。

构建说明：推送到 main 会自动触发 GitHub Actions 云端编译，生成未签名 IPA 并发布到 Releases。
