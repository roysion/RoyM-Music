# 性能基线（Instruments）

播放器已通过 `OSSignposter` 在 `com.roym.music` / `Playback` 分类下埋点：

- `Track load`：解析播放地址、校验流、构建 `AVPlayerItem` 并开始播放。
- `Prefetch next tracks`：预解析并准备队列后三首。
- `Prefetch previous track`：上一首缓存。
- `Crossfade preload`：交叉淡入淡出的 standby 预加载。

## 建议的基线场景

在真机 Release 构建上用 Instruments 的 **Points of Interest** 查看上面的区间，并用 **Time Profiler / Allocations / Hangs** 记录：

1. 冷启动 → 首页首屏出现。
2. 首页连续滚动 10 秒。
3. 搜索结果出现 → 连续滚动 10 秒。
4. 打开全屏播放器 → 连续上下滑切歌 10 次。
5. 播放一首在线歌曲，观察 `Track load` 和 `Prefetch next tracks` 的耗时。
6. 在队列中拖动排序、暂停/继续，确认没有持续的高频刷新。
7. 下载 3 首歌曲并暂停/恢复一次，观察下载队列与存储管理页面。

## 关注指标

- `Track load` P50/P95（首播与切歌）。
- 预缓存命中时切歌是否接近 `0ms` 网络等待。
- 播放页稳定播放时 CPU 是否维持在低水平，暂停/全屏歌词时不得继续高频刷新。
- 首页和搜索滚动时是否有持续的内存增长或掉帧。
- 下载续传是否只在暂停/失败时产生续传数据，正常完成后不残留。

> 播放器的高频状态（时间轴）已从全局 `PlaybackController` 分离为 `PlaybackClock`，频谱已彻底移除；因此本基线主要用于验证本地 UI、图片和网络解析的相对开销。
