// plugin-host 是歌词源插件的宿主进程,由引擎拉起,每个插件一个。全部逻辑在 internal/pluginhost。
package main

import "github.com/Yudaotor/lyrimuse/lyrimuse-engine/internal/pluginhost"

func main() {
	pluginhost.Main()
}
