package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"log"
	"maps"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"time"
)

// 歌词源插件在引擎里的总管:按设置里的开关把装着的插件登记成歌词来源、撤下来。没有整套功能的总开关:设置里一个插件
// 都没开(lyric_plugins.plugins 是空的)时它什么都不做:不读插件目录、不找 plugin-host、不碰登记表、不写状态文件。有开着的
// 时把插件目录过一遍(pluginstore.go),过了关、开关开着的插件各建一份「来源封装 + 网络出口 + 进程监管 + 落盘的存储」(pluginsource.go、pluginoutbound.go、
// pluginhostsupervisor.go、pluginstoragefile.go),整组交给 setDynamicLyricProviders;进程到第一次用到时才拉起。之后每隔 pluginRescanInterval
// 再对一遍:开关变了、插件文件换了、目录里多了少了,就把登记的那一组换成新的,用不上的进程收掉。
//
// 常驻进程跑着一个(startLyricPlugins),并把各插件加载没加载、进程怎么样写进给 App 读的状态文件;会问歌词源的一次性
// 子命令(手动搜索、设置页测试)开头对一遍、结束前收掉自己拉的进程(loadLyricPluginsOnce),不写状态文件。几个引擎进程
// 各登记各的、各拉各的 plugin-host。见 09 章决策 408、498。

// pluginRescanInterval:有开着的插件时多久对一遍插件目录。
const pluginRescanInterval = 2 * time.Second

// pluginStatusFileName:给 App 读的状态文件,在数据目录下。只在有开着的插件、常驻进程在跑时存在。
const pluginStatusFileName = clientName + "-lyric-plugins-status.json"

// pluginStatusFile 是状态文件的形状。
type pluginStatusFile struct {
	// UpdatedAt:写这份文件的时刻(unix 秒);PID:写它的引擎进程。
	UpdatedAt int64 `json:"updatedAt"`
	PID       int   `json:"pid"`
	// HostAvailable:引擎旁边有没有可用的 plugin-host 可执行文件。没有时插件一个都不加载,Plugins 为空。
	HostAvailable bool `json:"hostAvailable"`
	// Plugins:插件目录里的每个子目录一项,按目录名排。
	Plugins []pluginStatusEntry `json:"plugins"`
}

type pluginStatusEntry struct {
	// ID:子目录的名字(过了关的插件它就是清单的 id)。
	ID string `json:"id"`
	// State:"loaded" 或 "not_loaded"。
	State string `json:"state"`
	// Reason / Detail:没加载的原因代码(pluginNotLoaded*)和补充。
	Reason string `json:"reason,omitempty"`
	Detail string `json:"detail,omitempty"`
	// Version:清单的 version,过了关才有。
	Version string `json:"version,omitempty"`
	// Independent:这一次登记时它带着用户的「独立来源」声明(算一整家),加载了才有。
	Independent bool `json:"independent,omitempty"`
	// NeedsSetup:清单标了必填、用户还没填的设置项的名字;有这一栏时它不接任务。加载了才有。
	NeedsSetup []string `json:"needsSetup,omitempty"`
	// Folder:清单声明要一个文件夹时,它此刻的状态:ok、not_set(用户还没选)、unavailable(最近一次打不开)。加载了才有。
	Folder string `json:"folder,omitempty"`
	// Host:它的 plugin-host 进程,加载了才有。
	Host *pluginStatusHost `json:"host,omitempty"`
}

type pluginStatusHost struct {
	Running bool `json:"running"`
	// LoadError:插件脚本加载不了时的错误码。
	LoadError string `json:"loadError,omitempty"`
	// LastEnd:最近一次进程结束的原因(pluginHostEnd*)、退出码(被信号结束是 -1)、时刻。
	LastEnd *pluginStatusEnd `json:"lastEnd,omitempty"`
	// RetryAt:退避到什么时候(unix 秒),这之前不拉进程。
	RetryAt int64 `json:"retryAt,omitempty"`
}

type pluginStatusEnd struct {
	Reason   string `json:"reason"`
	ExitCode int    `json:"exitCode"`
	At       int64  `json:"at"`
}

// loadedPlugin 是登记着的一个插件。
type loadedPlugin struct {
	source     string
	digest     string
	supervisor *pluginHostSupervisor
	storage    *pluginFileStorage
	provider   LyricProvider
	// needsSetup:清单标了必填、用户还没填的设置项的名字。
	needsSetup []string
	// folder:它的文件夹。
	folder *pluginFolder
	// cover:引擎自己取这个来源交的封面时用的出口(pluginCoverRegistry),白名单和限额照它的清单。
	cover *pluginFetcher
}

// retire 收掉这个插件:进程收尾退出,存储里还没落盘的写入落盘。存储文件留着,停用不删。
func (p *loadedPlugin) retire() {
	p.supervisor.retire()
	p.storage.Flush()
}

type lyricPluginManager struct {
	// dir:插件目录;statusPath:状态文件,空 = 不写。
	dir, statusPath string
	policy          pluginHostPolicy
	kernel          pluginHostKernel
	// settings / hostPath / launch / register / scan:读开关、找可执行文件、拉起进程、换登记表、把插件目录过一遍
	// (scan 只在有开着的插件时调)。写成栏只为单测可换。
	settings func() lyricPluginSettings
	hostPath func() (string, error)
	launch   func(path string, stderrLine func(string)) (pluginHostHandle, error)
	register func([]LyricProvider, map[string]dynamicSourceGrant) error
	scan     func(root string, on map[string]bool, known map[string]*installedPlugin, health *pluginHealthLedger) []*installedPlugin
	logf     func(format string, args ...any)
	// dirty:某个插件的进程状态变了,该重写状态文件。
	dirty chan struct{}
	// health:自动停用的账本(pluginhealth.go);observe:要不要把任务的结论和进程的死因记进去。用户亲手点的测试
	// (设置页「测试」的子命令)不记。
	health  *pluginHealthLedger
	observe bool
	// trackIDs:声明了 externalIds 的插件,播放器报的平台曲目编号从哪读(TwoStageConfig.ExternalIDs);nil = 这个进程里
	// 不给。只有常驻进程接(startLyricPlugins):手动搜索、设置页「测试」的子命令不在播放现场。见 09 章决策 484。
	trackIDs func(ctx context.Context, q ProviderQuery, env RoundEnv, keys []string) map[string]string
	// peerIDs:声明了 peerIds 的插件,别的来源这一轮找到的平台曲目编号从哪读(TwoStageConfig.PeerIDs);nil = 这个进程里
	// 不给。同样只有常驻进程接。见 09 章决策 492。
	peerIDs func(ctx context.Context, env RoundEnv, keys []string) map[string]string

	mu sync.Mutex
	// active:有开着的插件、这一层在干活。一个都没开时下面几栏都是空的。
	active bool
	// loaded:登记着的插件,键是插件 id;registered:这一层往登记表里放过东西(撤的时候才需要动登记表)。
	loaded     map[string]*loadedPlugin
	registered bool
	// grants:上一次登记时交的用户声明(键是源名),只含带声明的来源。声明变了要重新登记,插件本身不用换。
	grants map[string]dynamicSourceGrant
	// scanned / known:最近一遍扫目录的结果,按目录名排的和按目录名查的。
	scanned []*installedPlugin
	known   map[string]*installedPlugin
	// hostMissing:上一遍没找到 plugin-host(只在变成找不到的那一遍记日志)。
	hostMissing bool
	// published:上一次写进状态文件的内容(不含时刻),一样就不重写。
	published []byte
}

// newLyricPluginManager:healthPath 是自动停用的记录存哪,空 = 只记在这个总管的内存里。
func newLyricPluginManager(dir, statusPath, healthPath string) *lyricPluginManager {
	m := &lyricPluginManager{
		dir: dir, statusPath: statusPath, policy: defaultPluginHostPolicy(), kernel: realPluginHostKernel(),
		settings: func() lyricPluginSettings { return features().LyricPlugins },
		hostPath: func() (string, error) { return pluginHostExecutablePath() },
		launch:   launchPluginHost,
		register: setDynamicLyricProvidersWith,
		scan:     scanInstalledPlugins,
		logf:     log.Printf,
		dirty:    make(chan struct{}, 1),
		observe:  true,
		loaded:   map[string]*loadedPlugin{},
	}
	m.health = newPluginHealthLedger(healthPath, func(format string, args ...any) { m.logf(format, args...) })
	m.health.onDisabled = kickLyricPlugins
	return m
}

func (m *lyricPluginManager) markDirty() {
	select {
	case m.dirty <- struct{}{}:
	default:
	}
}

// reconcile 把登记着的插件对成设置和插件目录此刻的样子。一个插件都没开时把这一层收干净(本来就没在干活的直接返回),
// 并把自动停用的记录全丢:各插件的开关都关着,跟扫目录时遇到关着的那一项同一个处理。
func (m *lyricPluginManager) reconcile() {
	m.mu.Lock()
	defer m.mu.Unlock()
	settings := m.settings()
	if !settings.anyOn() {
		if m.active {
			m.logf("lyrics: no plugin is switched on, unloading %d", len(m.loaded))
			m.shutDownLocked(true)
		}
		m.health.retain(nil)
		return
	}
	if !m.active {
		m.active = true
		m.logf("lyrics: plugins switched on")
	}
	hostPath, err := m.hostPath()
	if err != nil {
		if !m.hostMissing {
			m.hostMissing = true
			m.logf("lyrics: plugins are unavailable: %v", err)
		}
		m.scanned, m.known = nil, nil
		m.applyLocked("", nil)
		m.publishStatusLocked()
		return
	}
	m.hostMissing = false
	previous := m.known
	m.scanned = m.scan(m.dir, settings.On, previous, m.health)
	m.applyLocked(hostPath, settings.Independent)
	m.known = make(map[string]*installedPlugin, len(m.scanned))
	for _, p := range m.scanned {
		m.known[p.Dir] = p
		if before := previous[p.Dir]; before == nil || before.Reason != p.Reason || before.Detail != p.Detail || before.Digest != p.Digest {
			if p.loadable() {
				m.logf("lyrics: plugin:%s loaded (version %s)", p.Dir, p.Manifest.Version)
			} else {
				m.logf("lyrics: plugin directory %q not loaded: %s %s", p.Dir, p.Reason, p.Detail)
			}
		}
	}
	m.publishStatusLocked()
}

// applyLocked 把登记的那一组换成 m.scanned 里许加载的:内容没变的沿用原来那一份(连同它的进程),变了的另建;登记表
// 没收的那一个标成 rejected 再试。换完之后把用不上的收掉:不再登记的连同它名下的出站状态一起清,换了内容的只收进程。
// independent 是用户声明成独立来源的插件 id(设置里的那一份):只有许加载的那几个带得上,声明变了、插件没变时只重新登记。
func (m *lyricPluginManager) applyLocked(hostPath string, independent map[string]bool) {
	var next map[string]*loadedPlugin
	var grants map[string]dynamicSourceGrant
	for {
		next = map[string]*loadedPlugin{}
		grants = map[string]dynamicSourceGrant{}
		var providers []LyricProvider
		for _, p := range m.scanned {
			if !p.loadable() {
				continue
			}
			plugin := m.loaded[p.Dir]
			if plugin == nil || plugin.digest != p.Digest {
				plugin = m.newLoadedPlugin(p, hostPath)
			}
			next[p.Dir] = plugin
			providers = append(providers, plugin.provider)
			if independent[p.Dir] {
				grants[plugin.source] = dynamicSourceGrant{Independent: true}
			}
		}
		if samePlugins(next, m.loaded) && maps.Equal(grants, m.grants) {
			return
		}
		err := m.register(providers, grants)
		if err == nil {
			m.registered = len(providers) > 0
			for _, plugin := range next {
				if now, before := grants[plugin.source].Independent, m.grants[plugin.source].Independent; now != before {
					m.logf("lyrics: %s declared independent by the user: %t", plugin.source, now)
				}
			}
			m.grants = grants
			break
		}
		var rejected *dynamicSourceError
		if !errors.As(err, &rejected) || !m.markRejectedLocked(rejected) {
			m.logf("lyrics: plugins could not be registered: %v", err)
			return
		}
	}
	var wg sync.WaitGroup
	for id, plugin := range m.loaded {
		if next[id] == plugin {
			continue
		}
		forget := next[id] == nil
		wg.Go(func() {
			plugin.retire()
			if forget {
				forgetPluginSourceState(plugin.source)
			}
		})
	}
	wg.Wait()
	m.loaded = next
	m.publishCoverFetchersLocked()
}

// publishCoverFetchersLocked 把登记着的各来源的取图出口交给封面的来路表:之后引擎取它们交的封面走各自的出口,没登记着
// 的来源交的封面不取。
func (m *lyricPluginManager) publishCoverFetchersLocked() {
	fetchers := make(map[string]*pluginFetcher, len(m.loaded))
	for _, plugin := range m.loaded {
		fetchers[plugin.source] = plugin.cover
	}
	pluginCovers.setFetchers(fetchers)
}

func samePlugins(a, b map[string]*loadedPlugin) bool {
	if len(a) != len(b) {
		return false
	}
	for id, plugin := range a {
		if b[id] != plugin {
			return false
		}
	}
	return true
}

// markRejectedLocked 把登记表没收的那个插件标成不加载;在 m.scanned 里找不到它时返回 false。
func (m *lyricPluginManager) markRejectedLocked(rejected *dynamicSourceError) bool {
	for i, p := range m.scanned {
		if p.loadable() && p.Manifest.sourceName() == rejected.Source {
			refused := *p
			refused.Reason, refused.Detail = pluginNotLoadedRejected, rejected.Rule
			m.scanned[i] = &refused
			return true
		}
	}
	return false
}

// newLoadedPlugin 给一个过了关的插件建它在引擎里的那一份。不拉进程:进程到第一个任务才起。
func (m *lyricPluginManager) newLoadedPlugin(p *installedPlugin, hostPath string) *loadedPlugin {
	source := p.Manifest.sourceName()
	supervisor := newPluginHostSupervisor(source, m.policy, func(stderrLine func(string)) (pluginHostHandle, error) {
		return m.launch(hostPath, stderrLine)
	}, m.logf)
	supervisor.kernel = m.kernel
	supervisor.onChange = m.markDirty
	services := supervisor.services()
	outbound := newPluginOutbound(source, p.Manifest.Limits)
	services.HTTP, services.Gate = outbound, outbound
	storage := newPluginFileStorage(filepath.Join(m.dir, p.Dir, pluginStorageFileName), source, m.logf)
	services.Storage = storage
	services.Settings = newPluginSettings(p.Manifest, p.Settings)
	services.Secrets = newPluginSecrets(source, p.Manifest, services.Settings, pluginSecretReaderFor(p.Dir), m.logf)
	folder := newPluginFolder(p.Manifest, p.Settings)
	folder.onChange = m.markDirty
	services.Folder = folder
	supervisor.onEnded = storage.Flush
	plugin := newPluginSource(p.Manifest, p.Text, supervisor, services, supervisor.engineLimits())
	supervisor.attach(plugin)
	provider := newPluginLyricProvider(plugin)
	provider.cfg.ExternalIDs = m.trackIDs
	provider.cfg.PeerIDs = m.peerIDs
	id, digest, health := p.Dir, p.Digest, m.health
	provider.cfg.Suspended = func() bool { return health.suspended(id, digest) }
	needsSetup := services.Settings.missing()
	provider.cfg.NeedsSetup = func() bool { return len(needsSetup) > 0 || folder.missing() }
	// 试开一次只为状态文件说得出文件夹打不打得开;系统要弹授权框时这一步会等着,所以不在这里等它。
	go folder.probe()
	if m.observe {
		provider.cfg.OnTaskEnd = func(end twoStageTaskEnd) { health.observeTask(id, digest, end) }
		supervisor.onEndReason = func(reason string) {
			if pluginEndIsMemory(reason) {
				health.noteMemoryOverrun(id, digest, time.Time{})
			}
		}
	}
	cover := &pluginFetcher{source: source, hosts: p.Manifest.Hosts, maxResponseBytes: p.Manifest.Limits.MaxResponseBytes, doer: outbound, gate: outbound}
	return &loadedPlugin{
		source: source, digest: p.Digest, supervisor: supervisor, storage: storage, provider: provider, needsSetup: needsSetup,
		folder: folder, cover: cover,
	}
}

// forgetPluginSourceState 清掉一个不再登记的插件按源名留在出站这一层的东西:熔断器里的冷却和失败计数、出站闸里带它
// 标签的接口熔断 / 后台暂停、小时额度(连同额度文件里的记录)、每日额度的记录(同样连文件)、在途名额通道,再把插件
// 传输层的空闲连接关掉。自动停用的记录不在这里清(pluginhealth.go):被自动停用的插件也走这里。
// 返回额度文件里有没有删掉它那一份(出站闸没接额度文件时恒为 false)。
func forgetPluginSourceState(source string) (budgetFileRewritten bool) {
	sharedLyricSourceBreaker().forgetSource(source)
	guard := sharedHostGuard()
	guard.forgetTaggedSource(source)
	budgetFileRewritten = guard.forgetSourceBudget(source)
	forgetSourceDayQuota(source)
	forgetLyricSourceSlots(source)
	pluginHTTPTransport.CloseIdleConnections()
	return budgetFileRewritten
}

// shutDownLocked 把这一层收干净:登记的插件全撤、进程全收、状态文件删掉。forget 为 true 时(开着的插件一个不剩)连同各插件
// 名下的出站状态一起清;引擎自己要退出时不清:额度文件是几个引擎进程共用的。
func (m *lyricPluginManager) shutDownLocked(forget bool) {
	if m.registered {
		if err := m.register(nil, nil); err != nil {
			m.logf("lyrics: plugins could not be unregistered: %v", err)
		}
		m.registered = false
	}
	var wg sync.WaitGroup
	for _, plugin := range m.loaded {
		wg.Go(func() {
			plugin.retire()
			if forget {
				forgetPluginSourceState(plugin.source)
			}
		})
	}
	wg.Wait()
	m.loaded = map[string]*loadedPlugin{}
	m.publishCoverFetchersLocked()
	m.grants = nil
	m.scanned, m.known = nil, nil
	m.active, m.hostMissing = false, false
	if m.published != nil {
		if err := os.Remove(m.statusPath); err != nil {
			noteFileErr("remove", m.statusPath, err)
		}
		m.published = nil
	}
}

// shutDown:引擎自己要退出。
func (m *lyricPluginManager) shutDown() {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.shutDownLocked(false)
}

// status:此刻的状态文件内容(时刻和进程号由调用方填)。
func (m *lyricPluginManager) statusLocked() pluginStatusFile {
	status := pluginStatusFile{HostAvailable: !m.hostMissing, Plugins: []pluginStatusEntry{}}
	for _, p := range m.scanned {
		entry := pluginStatusEntry{ID: p.Dir, State: "not_loaded", Reason: p.Reason, Detail: p.Detail}
		if p.Manifest != nil {
			entry.Version = p.Manifest.Version
		}
		if plugin := m.loaded[p.Dir]; plugin != nil && p.loadable() {
			entry.State = "loaded"
			entry.Independent = m.grants[plugin.source].Independent
			entry.NeedsSetup = plugin.needsSetup
			entry.Folder = plugin.folder.state()
			state := plugin.supervisor.state()
			host := &pluginStatusHost{Running: state.Running, LoadError: state.LoadError}
			if state.LastEnd.Reason != "" {
				host.LastEnd = &pluginStatusEnd{Reason: state.LastEnd.Reason, ExitCode: state.LastEnd.ExitCode, At: state.LastEnd.At.Unix()}
			}
			if !state.RetryAt.IsZero() {
				host.RetryAt = state.RetryAt.Unix()
			}
			entry.Host = host
		}
		status.Plugins = append(status.Plugins, entry)
	}
	return status
}

// publishStatusLocked 把状态写进状态文件;内容跟上一次写的一样就不写。只在这一层在干活时调。
func (m *lyricPluginManager) publishStatusLocked() {
	if m.statusPath == "" || !m.active {
		return
	}
	status := m.statusLocked()
	body, err := json.Marshal(status)
	if err != nil || bytes.Equal(body, m.published) {
		return
	}
	status.UpdatedAt, status.PID = time.Now().Unix(), os.Getpid()
	data, err := json.MarshalIndent(status, "", "  ")
	if err != nil || writeFileAtomic(m.statusPath, data) != nil {
		return
	}
	m.published = body
}

func (m *lyricPluginManager) publishStatus() {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.publishStatusLocked()
}

func (m *lyricPluginManager) isActive() bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.active
}

// run 是常驻进程里的那个循环:开头对一遍;之后有开着的插件时每隔 pluginRescanInterval 对一遍,一个都没开时只等 kick
// (设置里的开关变了),不定时醒来。ctx 结束时把这一层收干净再返回。
func (m *lyricPluginManager) run(ctx context.Context, kick <-chan struct{}) {
	var ticker *time.Ticker
	var tick <-chan time.Time
	defer func() {
		if ticker != nil {
			ticker.Stop()
		}
	}()
	for {
		m.reconcile()
		switch active := m.isActive(); {
		case active && ticker == nil:
			ticker = time.NewTicker(pluginRescanInterval)
			tick = ticker.C
		case !active && ticker != nil:
			ticker.Stop()
			ticker, tick = nil, nil
		}
		for waiting := true; waiting; {
			select {
			case <-ctx.Done():
				m.shutDown()
				return
			case <-m.dirty:
				m.publishStatus()
			case <-kick:
				waiting = false
			case <-tick:
				waiting = false
			}
		}
	}
}

// lyricPluginKick:设置里歌词源插件的开关变了(featuresreload.go 发),常驻的那个循环收。
var lyricPluginKick = make(chan struct{}, 1)

func kickLyricPlugins() {
	select {
	case lyricPluginKick <- struct{}{}:
	default:
	}
}

// residentLyricPlugins:常驻进程里的那一个总管;别的进程里是 nil。
var residentLyricPlugins atomic.Pointer[lyricPluginManager]

// syncLyricPluginsNow:常驻进程里把设置文件和插件目录当场重读、对一遍,返回时刚停用、刚删掉目录的插件已经撤掉登记、
// 进程已经收掉。按来源清歌词之前调(pluginsourcepurge.go)。没有常驻的总管、一个插件都没开时什么都不做。
func syncLyricPluginsNow() {
	m := residentLyricPlugins.Load()
	if m == nil {
		return
	}
	reloadFeaturesNow()
	m.reconcile()
}

// startLyricPlugins 在常驻进程里把歌词源插件这一层跑起来:先对一遍(返回时该登记的已经登记),之后在后台跟着设置和
// 插件目录走。返回的 stop 让它收干净(登记撤掉、进程回收)并等它做完,引擎退出前调。
func startLyricPlugins(ctx context.Context) (stop func()) {
	m := newLyricPluginManager(configFilePath(pluginsDirName), configFilePath(pluginStatusFileName), pluginHealthFilePath())
	seedPluginCoverOrigins()
	m.peerIDs = roundPeerTrackIDs
	m.trackIDs = playerReportedTrackIDs
	m.reconcile()
	residentLyricPlugins.Store(m)
	ctx, cancel := context.WithCancel(ctx)
	done := make(chan struct{})
	go func() {
		defer close(done)
		m.run(ctx, lyricPluginKick)
	}()
	return func() {
		residentLyricPlugins.CompareAndSwap(m, nil)
		cancel()
		<-done
	}
}

// loadLyricPluginsOnce 给会问歌词源的一次性子命令用:在发任何请求之前把开着的插件登记好。返回的 stop 收掉这个进程
// 拉起的 plugin-host,子命令结束前调。observe 为 false 时这个进程里出的错不计进自动停用(设置页「测试」);被自动停用的
// 插件两种都不加载。
func loadLyricPluginsOnce(observe bool) (stop func()) {
	m := newLyricPluginManager(configFilePath(pluginsDirName), "", pluginHealthFilePath())
	m.observe = observe
	m.reconcile()
	return m.shutDown
}

// pluginHealthFilePath:自动停用的记录存哪。没有数据目录(configFilePath 交回的不是绝对路径)时不存盘。
func pluginHealthFilePath() string {
	if p := configFilePath(pluginHealthFileName); filepath.IsAbs(p) {
		return p
	}
	return ""
}
