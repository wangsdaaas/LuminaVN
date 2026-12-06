; LuminaVN 内置 KAG3 演示剧本
*start|序章 · 星尘观测台
[eval exp="f.affinity = 0"]
[eval exp="f.route = 'none'"]
[playbgm storage="assets/bgm_starlight.wav" loop=true]
[image storage="assets/bg_night.png" layer=base page=fore]

夜风轻拂过山顶观测台的栏杆，漫天星光倒映在深蓝色的夜空里。[p]

[image storage="assets/char_sena_normal.png" layer=0 page=back pos=center visible=true]
[trans method=crossfade time=450]
[wt]

【星奈】欢迎来到 LuminaVN！你现在看到的，就是运行在原生 iOS SwiftUI 引擎上的 KAG3 演示剧本。[p]
【星奈】不需要付费解锁，也不限制导入数量——你可以自由导入 KiriKiri、ONScripter 或 HTML5 视觉小说。[p]

[playse storage="assets/se_chime.wav"]
[image storage="assets/char_sena_smile.png" layer=0 page=fore pos=center visible=true]
【星奈】试试点击下方控制栏的「历史」「快存」「存档」「自动」或「旋转」按钮吧。接下来，你想先去哪里看看？[r]

[link storage="route_star.ks" target="*observatory"]前往穹顶望远镜（测试分支与变量系统）[endlink][r]
[link storage="route_moon.ks" target="*balcony"]留在露天露台看月光（测试转场与震屏特效）[endlink][r]
[s]
