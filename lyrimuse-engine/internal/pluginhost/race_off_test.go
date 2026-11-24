//go:build !race

package pluginhost

// raceEnabled:这份测试二进制是带竞态检测编的。
const raceEnabled = false
