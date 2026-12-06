*observatory|星空穹顶
[eval exp="f.affinity += 10"]
[eval exp="f.route = 'star'"]
[backlay]
[image storage="assets/bg_observatory.png" layer=base page=back]
[image storage="assets/char_sena_smile.png" layer=0 page=back pos=left visible=true]
[trans method=crossfade time=500]
[wt]

[playse storage="assets/se_chime.wav"]
【星奈】观测穹顶缓缓打开了！当前好感度变量已经通过 TJS 表达式自动更新为：&f.affinity; 点。[p]

[if exp="f.affinity >= 10"]
【星奈】太棒了，你触发了高好感度分支！LuminaVN 的原生 KAG3 运行时支持变量、条件分支、宏定义、XP3 封包和 TLG5/TLG6 图像解码。[p]
[else]
【星奈】这里是普通分支对话。[p]
[endif]

[backlay]
[image storage="assets/bg_dawn.png" layer=base page=back]
[image storage="assets/char_sena_smile.png" layer=0 page=back pos=center visible=true]
[trans method=crossfade time=650]
[wt]

【星奈】天色渐渐亮起来了。演示到这里告一段落，你可以随时返回游戏库导入你自己的视觉小说，或者重新体验另一条路线！[r]

[link storage="first.ks" target="*start"]重新开始演示[endlink][r]
[s]
