# 搞节奏足迹交接

搞行程 V1.01 读取现用的搞节奏 schema 1 足迹 SQLite。Windows 默认来源为 `%APPDATA%\GaoSeries\Rhythm\Integration\Modules\Footprints\footprints.sqlite`。macOS 来源为 `~/Library/Group Containers/5G96498KGJ.com.gaojiezou.rhythm/Integration/Modules/Footprints/footprints.sqlite`，并检查同组的 Integration authority。原资料和照片位于原处。

## 建议升级顺序

1. 安装搞行程 V1.01。在足迹页执行「导入或重新核对」。Mac 优先退出搞节奏后读取旧共享组，系统要求时可手动选择足迹库文件夹。
2. 在搞行程搜索一条旧足迹，核对日期精度、地点、旧旅程名和照片，再把一条旧足迹关联到必要的新行程。重新导入时，同一访问编号保留已有的本机行程关联。
3. 随后使用配套搞节奏 V4.14 的对应平台构建。Windows 构建 8 检查新安装的协议、回执和资料内容。Mac 构建 16 还需原签名实机运行 `--prepare-rhythm-handoff`，详见 Mac 说明。
4. 搞节奏提前更新时，旧入口保持可用。通过交接检查后，旧桌面入口、原链接与小组件转往搞行程。原库变化、接收资料损坏、目标卸载或签名/注册失效时，旧入口可继续使用。旧旅行列车和完整统计状态仍由来源持有，旧照片、原始记录和游玩进度均保存在资料或原库中。

## 迁移可重试

迁移逐条保留历史记录、日期精度、地点、旧旅程索引、照片索引和可识别的新视图。未知记录和旧统计偏好保存在迁移记录中。已经核验的同内容照片只存一份，也保留原库中已登记但暂未关联某条足迹的照片。出现不可读记录、旧照片缺失或摘要变化时，先修复原库或照片权限，再重新核对。迁移回执只在目标资料提交并重新读取确认后生成，失败后可再次尝试。

## 旧链接和资料路径

| 平台 | 原库与权限 | 接收资料与回执 | 旧链接通过校验后的去向 |
| --- | --- | --- | --- |
| Windows | `%APPDATA%\GaoSeries\Rhythm\Integration\Modules\Footprints\footprints.sqlite`，照片在同级 `Photos`。`GAOJIEZOU_DATA_DIR` 指向已有的节奏资料根目录，隔离验收可从 `--legacy-dir` 明确指定旧足迹目录。 | `%APPDATA%\GaoSeries\GaoXingCheng` 下的 `library.json`、`attachments\<SHA-256>` 和 `footprints-windows-handoff.json`。 | `gaojiezou://footprints`、`/map`、`/trips`、`/timeline`、`/resident-city`、`/train` 及旧解析器兼容写法统一打开 `gaoxingcheng://footprints`。`gaozuji://` 兼容写法由旧解析器接受，Windows 候选的 MSI 注册 `gaojiezou`。 |
| macOS | `~/Library/Group Containers/5G96498KGJ.com.gaojiezou.rhythm/Integration/Modules/Footprints/footprints.sqlite`，照片在同级 `Photos`。自动读取须通过该旧 App Group、整合权威文件和签名授权。也可在搞行程里手动选旧足迹目录。 | `~/Library/Application Support/GaoSeries/GaoXingCheng` 下的 `library.json`、`attachments/<SHA-256>` 和 `footprints-mac-handoff.json`。正式回执由签名应用显式生成。 | `gaojiezou://footprints` 及 `gaozuji://` 别名由旧宿主转交给签名的 `/Applications/搞行程.app`，使用 `gaoxingcheng://footprints` 并携带原路径和查询参数。例如旧地图小组件的 `/map?scope=world` 仍传递给搞行程。搞行程根据路径动作打开足迹页，有地图时应用 world 或 china 范围。`train`、`export`、`import`、`undo` 继续走原应用。 |

Windows 旧宿主在转发前会查验当前用户 `HKCU\Software\Classes\gaoxingcheng` 注册，确认协议命令指向存在的 `GaoXingCheng.exe`，再比对回执中的旧库路径、数据库内容摘要、访问编号和照片。它也读取目标 `library.json` 和各照片验证迁移确实完整。证明缺失或过期、接收照片损坏，或启动出错时，旧链接仍打开搞节奏。Mac 候选在启动时比对现有旧库与新库证据，在打开时还会重新检查目标签名。旧库有变化后应重新生成回执并重开搞节奏。正式签名和 WidgetKit 点击须在原签名 Mac 实测。

## Windows 隔离复测

旧工作树的 87 项 Windows 回归中，`tests/test_footprint_handoff.py` 验证真实 SQLite 内容、接收资料、照片和失败回落。`tests/test_windows_desktop.py` 验证旧别名解析和没有交接时的原窗口路由。可从搞节奏候选的 `windows` 目录单独重跑两组。

```powershell
python -B -m pytest -q -p no:cacheprovider tests/test_footprint_handoff.py tests/test_windows_desktop.py
```

下列补充检查从搞行程仓库根目录执行。它使用本机合成旧库和搞行程真实导入器，捕获旧宿主准备传给已验证目标的命令参数。检查使用隔离资料和模拟注册，正式安装的 Windows 协议注册见 [Windows 快捷方式与协议验收](Windows-shortcut-verification.json)。

```powershell
$old = (Resolve-Path '..\GaoSeriesAcceptance\GaoJieZou-footprints-handoff\windows\src').Path
$new = (Resolve-Path '.\windows').Path
$priorPythonPath = $env:PYTHONPATH
try {
    $env:PYTHONPATH = "$new;$old"
    @'
from contextlib import ExitStack
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Lock
from types import SimpleNamespace
from unittest.mock import patch

from gaojiezou.desktop import WindowsDesktop, route_index
from gaojiezou.footprint_handoff import FootprintHandoff
from gaojiezou.store import RhythmStore
from store import Library

links = (
    "gaojiezou://footprints", "gaojiezou://footprints/map",
    "gaojiezou://footprints/trips", "gaojiezou://footprints/timeline",
    "gaojiezou://footprints/resident-city", "gaojiezou://footprints/residentCity",
    "gaojiezou://footprints/home", "gaojiezou://footprints/train",
    "gaojiezou://footprints/game", "gaozuji://", "gaozuji://map", "gaozuji://train",
)
with TemporaryDirectory() as directory, ExitStack() as closing:
    root = Path(directory)
    rhythm = RhythmStore(root / "rhythm")
    rhythm.create_library()
    for database in (rhythm.footprints, rhythm.health, rhythm.sleep):
        closing.callback(database.close)
    visit = rhythm.footprints.save_visit({"cityID": "cn-420100"}, rhythm.now())
    asset = rhythm.footprints.add_photo(visit["id"], "synthetic.png", b"synthetic legacy bytes", rhythm.now())
    source = rhythm.footprints.path
    source_bytes = source.read_bytes()
    destination = root / "travel"
    executable = root / "GaoXingCheng.exe"
    executable.write_bytes(b"synthetic registered executable")
    rhythm.footprint_handoff = FootprintHandoff(source, destination, locate=lambda: executable)
    server = SimpleNamespace(store=rhythm, lock=Lock(), url="http://127.0.0.1:8787", window_revision=0)
    desktop = WindowsDesktop(server, "isolated-handoff")
    fallback = []
    desktop.browser = SimpleNamespace(show=fallback.append)

    with patch("gaojiezou.footprint_handoff.subprocess.Popen") as launch:
        desktop._show_main(route_index(links[0]))
        launch.assert_not_called()
        assert "gaojiezou%3A%2F%2Ffootprints" in fallback.pop()

        library = Library(destination, source)
        _, first = library.import_legacy()
        _, repeated = library.import_legacy()
        assert first["added"] == 1 and repeated["added"] == 0
        for link in links:
            desktop._show_main(route_index(link))
        assert not fallback and launch.call_count == len(links)
        for call in launch.call_args_list:
            assert call.args[0] == [str(executable), "gaoxingcheng://footprints"]
        assert source.read_bytes() == source_bytes

        (destination / "attachments" / asset["sha256"]).unlink()
        desktop._show_main(route_index(links[0]))
        assert launch.call_count == len(links)
        assert "gaojiezou%3A%2F%2Ffootprints" in fallback.pop()
print(f"PASS {len(links)} old URIs, original database unchanged, receipt and attachment fallback")
'@ | python -B -
    if ($LASTEXITCODE -ne 0) { throw '足迹链接隔离验收失败。' }
} finally {
    $env:PYTHONPATH = $priorPythonPath
}
```

## 搞节奏候选交接

迁出候选在独立工作树的 `codex/footprints-handoff-4.14` 分支，本地提交 `253ed99f8308d6216b777d480e22ea17957e7f24`，基于 `49d98e1b`。Windows 涉及协议、今天/工作台/乐园入口、桌面足迹小组件和写入守卫，版本为 4.14+8。Mac 涉及宿主、足迹模块、工作区入口、WidgetKit 路由和签名验证，版本为 4.14+16。

- Windows 修改 `windows/README.md`、`windows/src/gaojiezou/{desktop,footprint_handoff,store,version,web,widgets}.py`、`windows/src/gaojiezou/assets/{app,estate-ui,rhythm-ui}.js`、`windows/tests/{test_footprint_handoff.py,test_windows_port.py,world_browser_smoke.mjs}`。
- Mac 修改 `Host/{AppMain,FootprintsHandoff}.swift`、`Info.plist`、`Module.swift`、`Sources/{WorkspaceContentView,WorkspaceViews}.swift`、`Tests/test_no_backup_ui.py`、`docs/V4.14-footprints-handoff-mac.md`、`scripts/verify_macos_candidate.sh`。

Windows 候选通过 87 项回归。使用搞行程实际生成的合成回执，验证首次迁入、重跑零新增、旧应用接收回执，以及接收附件丢失时恢复旧入口。Mac 候选通过无备份静态检查，仍需在使用原签名的 Apple Silicon Mac 上验证真实 App Group、开发签名、窗口和 WidgetKit。

候选仍在本地，搞节奏原会话负责两端复核、打包、推送、安装和正式退役。复核 Windows 候选时同时关注旅行列车的旧入口。交接生效后，当前 Windows 候选把该入口转向新足迹页，旧库仍保有列车进度。Mac 候选保留原列车玩法入口。
