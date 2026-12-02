// Text of the App Store screenshots, keyed by the app's language codes (capture.sh maps them to simulator locales,
// upload names map to App Store Connect's). `font` is the Google Fonts family for headlines and body; without it,
// headlines use condensed SF Pro (Latin, Cyrillic, Vietnamese). `rtl` lays the text out right to left.
// In a title, [brackets] mark words for the yellow highlighter (on the paper and ink posters).
// `overview.trust` labels the open source, no server and on-device icons along the bottom of the first poster.
// `connect.ways` are the four ways in, in the order PostHog, Google Play, App Store, RevenueCat.
// `revenue.sticker` repeats an order on that language's revenue screenshot.
window.COPY = {
  "zh-Hans": {
    font: "Noto Sans SC",
    overview: { title: ["用户、收入、评论", "一个 App 全看到"], trust: ["开源", "没有服务器", "数据只在本机"] },
    connect: { title: ["[登录]一下，", "数据就来了"], sub: "连上一个平台，就能开始", ways: ["账号登录", "Google 登录", "搜名字就行", "粘贴只读密钥"] },
    refresh: { title: ["刷一下，", "看今天[涨了多少]"], sub: "新用户、新订单，涨多少亮多少" },
    revenue: { title: ["今天赚了多少，", "一眼看到"], sub: "所有项目加在一起，每一笔订单都在", sticker: "+$192" },
    stores: { title: ["评分和评论，", "两个商店[一起看]"], sub: "App Store 和 Google Play，全球每个地区" },
    widgets: { title: ["不用打开 App，", "[桌面上]就能刷"], sub: "桌面和锁屏小组件 · Pro" },
    privacy: { title: ["密钥只存在", "你的 iPhone 上"], sub: "你连接的账号和数据，不经过我们的服务器",
      rows: [["直连", "数据直接来自各个平台"], ["本机", "账号和密钥存在 iPhone 钥匙串"], ["开源", "代码全部公开，随时可查"]] },
  },
  en: {
    overview: { title: ["Users, revenue,", "reviews.", "All in one app."], trust: ["Open source", "No servers", "Stays on device"] },
    connect: { title: ["[Sign in.]", "That’s the setup."], sub: "Connect any one of them to start.", ways: ["Sign in", "Google sign-in", "Search the name", "Paste a read-only key"] },
    refresh: { title: ["One tap.", "See [what went up]."], sub: "New users, new sales. Every gain lights up." },
    revenue: { title: ["Today’s revenue,", "at a glance."], sub: "Every project added up, down to each order.", sticker: "+$192" },
    stores: { title: ["Ratings & reviews", "from [both stores]."], sub: "App Store and Google Play, in every region." },
    widgets: { title: ["Refresh right from", "your [Home Screen]."], sub: "Home and Lock Screen widgets · Pro" },
    privacy: { title: ["Your keys stay", "on your iPhone."], sub: "Your accounts and data never pass through our servers.",
      rows: [["Direct", "Data comes straight from each platform"], ["On device", "Accounts and keys live in the iPhone Keychain"], ["Open source", "Every line of code is public"]] },
  },
};
