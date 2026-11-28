import AppKit
import Darwin
import Foundation
import ImageIO
import WebKit

@MainActor
enum NativeSmoke {
    enum SheetAction { case accept, cancel, close }
    private static var nextSheet: (message: String, action: SheetAction)?
    private static let tripTitle = "合成远行"
    private static let flight = "航班 XA123 候机验证"
    private static let meeting = "合成会务交流"
    private static let card = """
        BEGIN:VCALENDAR
        VERSION:2.0
        PRODID:-//GaoXingCheng//Native Smoke//EN
        BEGIN:VEVENT
        UID:gaoxingcheng-native-smoke-ics
        SUMMARY:合成会务交流
        DTSTART;TZID=Asia/Shanghai:20990103T023000
        DTEND;TZID=Asia/Shanghai:20990103T033000
        LOCATION:合成会场北门
        END:VEVENT
        END:VCALENDAR
        """

    static func run(_ browser: WKWebView, store: LibraryStore, source: URL) async {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(90))
            fail("原生 WebKit 验证超过 90 秒。")
        }
        do {
            try await wait(browser, "document.querySelector('#content')?.textContent.includes('还没有行程')", "首次空资料启动")
            try await require(browser, """
                if (typeof window.gaoNative !== 'function' || !window.GaoInbox || !window.GaoPlanner) return false;
                try { await window.gaoNative('aiFetch', {id:'native-url', url:'http://127.0.0.1/'}); }
                catch (error) { return String(error?.message ?? error).includes('公开'); }
                return false;
                """, "经实际 WKWebView 桥拒绝本机地址")
            nextSheet = ("合成验证接受", .accept)
            try await require(browser, "return window.confirm('合成验证接受');", "WebKit 确认接受")
            nextSheet = ("合成验证取消", .cancel)
            try await require(browser, "return !window.confirm('合成验证取消');", "WebKit 确认取消")
            nextSheet = ("合成验证关闭", .close)
            try await require(browser, "return !window.confirm('合成验证关闭');", "关闭原生确认按取消办理")
            try await ingest(browser)
            try await verifyDraftDeletion(browser)
            try await verifyPlanner(browser)
            try await migrate(browser)
            try await verifyTrainEntry(browser)
            try await reopen(browser)
            try inspectPersisted(store, source: source)
            print("通过 Mac 原生 WKWebView 验证：本机桥、原生确认、订单与日历收件、行程和旧足迹重载、旅行列车窗口和深链。")
            exit(0)
        } catch {
            fail(error.localizedDescription)
        }
    }

    static func takeSheetAction(_ message: String) -> SheetAction? {
        guard let pending = nextSheet, pending.message == message else { return nil }
        nextSheet = nil
        return pending.action
    }

    private static func verifyTrainEntry(_ browser: WKWebView) async throws {
        try await require(browser, """
            const state = await window.gaoNative('bootstrap', {});
            if (!state.nativeTrain) return false;
            return (await window.gaoNative('openTrain', {})).opened === true;
            """, "通过实际 WebKit 桥打开原生列车窗口")
        guard let train = NSApp.windows.first(where: { $0.title == "旅行列车" && $0.isVisible }),
              let route = URL(string: TrainTransfer.route) else { throw Failure(step: "旅行列车窗口不可见") }
        train.close()
        NSApp.delegate?.application?(NSApp, open: [route])
        guard train.isVisible else { throw Failure(step: "列车深链没有重开原列车窗口") }
        train.close()
        browser.window?.makeKeyAndOrderFront(nil)
    }

    private static func ingest(_ browser: WKWebView) async throws {
        let sms = flight + "\n出行 2099-01-02 23:30\n预订号: ZXSMOKE123"
        try await require(browser, """
            document.querySelector('[data-page=inbox]').click();
            const input = document.querySelector('#inbox-manual');
            input.value = sms;
            input.dispatchEvent(new Event('input',{bubbles:true}));
            input.form.requestSubmit();
            return true;
            """, "提交本机确认文字", arguments: ["sms": sms])
        try await wait(browser, "document.querySelector('.inbox-draft h3')?.textContent.includes('XA123')", "确认文字生成草稿")
        try await require(browser, """
            document.querySelector('.inbox-draft [data-action=inbox-review]').click();
            const form = document.querySelector('#editor');
            if (!form || form.elements.confirmation.value !== 'ZXSMOKE123') return false;
            const values = {zone:'Asia/Shanghai', endDate:'2099-01-03', endTime:'02:20',
                            endZone:'Asia/Tokyo', target:'new', newTitle:title};
            for (const [name, value] of Object.entries(values)) form.elements[name].value = value;
            form.requestSubmit();
            return true;
            """, "校对航班时区并合入新行程", arguments: ["title": tripTitle])
        try await wait(browser, "document.querySelector('.timeline-item')?.textContent.includes('跨午夜') && document.querySelector('.timeline-item')?.textContent.includes('跨时区')",
                       "跨午夜和跨时区提示")
        try await require(browser, """
            document.querySelector('[data-page=inbox]').click();
            const input = document.querySelector('input[data-inbox-file=ics]');
            const file = new File([data], 'fixture.ics', {type:'text/calendar'});
            try {
                const transfer = new DataTransfer();
                transfer.items.add(file);
                input.files = transfer.files;
            } catch {}
            if (input.files?.length !== 1) Object.defineProperty(input, 'files', {value:[file]});
            input.dispatchEvent(new Event('change',{bubbles:true}));
            return true;
            """, "从 WebKit File 输入提交合成日历", arguments: ["data": card])
        try await wait(browser, "document.querySelector('.inbox-draft h3')?.textContent === '合成会务交流'",
                       "日历生成会场草稿")
        try await require(browser, """
            document.querySelector('.inbox-draft [data-action=inbox-review]').click();
            const form = document.querySelector('#editor');
            if (form.elements.zone.value !== 'Asia/Shanghai' || form.elements.address.value !== '合成会场北门') return false;
            form.elements.target.value = [...form.elements.target.options].find(option => option.textContent === title)?.value ?? '';
            if (!form.elements.target.value) return false;
            form.requestSubmit();
            return true;
            """, "把日历合入已有行程", arguments: ["title": tripTitle])
        try await wait(browser, "document.querySelectorAll('.timeline-item').length === 2", "两张草稿合入行程")
    }

    private static func verifyPlanner(_ browser: WKWebView) async throws {
        try await require(browser, """
            document.querySelector('[data-page=trips]').click();
            document.querySelector('.trip-tile').click();
            return true;
            """, "重开已合入行程")
        try await require(browser, """
            const flight = [...document.querySelectorAll('.timeline-item')].find(row => row.textContent.includes('XA123'));
            flight.querySelector('[data-action=planner-shift-open]').click();
            return true;
            """, "打开改签")
        try await wait(browser, "!!document.querySelector('#f-shiftMinutes')", "等待改签窗口")
        try await require(browser, """
            document.querySelector('#f-shiftMinutes').value = '90';
            document.querySelector('[data-action=planner-shift-preview]').click();
            return true;
            """, "提交改签预览")
        try await wait(browser, "document.querySelectorAll('.planner-shift-row').length === 2", "预览改签后的两项安排")
        try await require(browser, "document.querySelector('[data-action=planner-shift-commit]').click(); return true;", "应用批量平移")
        try await wait(browser, "document.querySelector('.timeline-item')?.textContent.includes('01:00')",
                       "平移结果在时区和日期中生效")
        try await require(browser, """
            const form = document.querySelector('.check-add');
            form.elements.text.value = '保留合成票据';
            form.elements.group.value = '交通';
            form.requestSubmit();
            return true;
            """, "通过实际清单表单保存分组")
        try await wait(browser, """
            document.querySelector('.planner-check-group')?.textContent.includes('交通') &&
            document.querySelector('.planner-check-group')?.textContent.includes('保留合成票据')
            """, "分组事项展示")
        try await require(browser, "document.querySelector('[data-action=planner-template-open]').click(); return true;", "打开保存模板窗口")
        try await wait(browser, "!!document.querySelector('#f-templateTitle')", "等待保存模板窗口")
        try await require(browser, """
            document.querySelector('#f-templateTitle').value = '合成交通模板';
            document.querySelector('[data-action=planner-template-save]').click();
            return true;
            """, "保存独立清单模板")
        try await wait(browser, "document.querySelector('#toast')?.textContent.includes('清单模板已保存')", "确认模板写入")
        try await require(browser, """
            document.querySelector('[data-page=today]').click();
            return !!document.querySelector('#planner-countdown') &&
              document.querySelector('#planner-today')?.textContent.includes('XA123');
            """, "今天入口显示下一项和倒计时")
    }

    private static func verifyDraftDeletion(_ browser: WKWebView) async throws {
        try await require(browser, """
            document.querySelector('[data-page=inbox]').click();
            const input = document.querySelector('#inbox-manual');
            input.value = '只用于校验取消和删除的独立草稿';
            input.dispatchEvent(new Event('input',{bubbles:true}));
            input.form.requestSubmit();
            return true;
            """, "准备独立可删除草稿")
        try await wait(browser, "!!document.querySelector('.inbox-draft [data-action=inbox-remove]')", "验证删除按钮")
        nextSheet = ("移除此草稿？", .cancel)
        try await require(browser, """
            document.querySelector('.inbox-draft [data-action=inbox-remove]').click();
            return !!document.querySelector('.inbox-draft');
            """, "取消删除后草稿保留")
        nextSheet = ("移除此草稿？", .accept)
        try await require(browser, """
            document.querySelector('.inbox-draft [data-action=inbox-remove]').click();
            return true;
            """, "确认删除草稿")
        try await wait(browser, "document.querySelector('#content')?.textContent.includes('收件箱为空')", "正式写入删除结果")
        guard nextSheet == nil else { throw Failure(step: "标准删除路径没有打开原生确认") }
    }

    private static func migrate(_ browser: WKWebView) async throws {
        try await require(browser, """
            document.querySelector('[data-page=footprints]').click();
            document.querySelector('.migration').open=true;
            document.querySelector('[data-action=import]').click();
            return true;
            """, "通过界面导入实际合成 SQLite 源")
        try await wait(browser, """
            document.querySelectorAll('.visit').length === 4 &&
            !!document.getElementById('anchor-rhythm:day')?.querySelector('[data-action=attachment]')
            """, "旧 ID 与照片在界面出现")
        try await require(browser, """
            document.getElementById('anchor-rhythm:day').querySelector('[data-action=edit-visit]').click();
            const form = document.querySelector('#editor');
            form.elements.tripId.value = [...form.elements.tripId.options].find(option => option.textContent === title)?.value ?? '';
            form.elements.tripId.dispatchEvent(new Event('change',{bubbles:true}));
            return Boolean(form.elements.tripId.value);
            """, "旧足迹选择关联行程", arguments: ["title": tripTitle])
        try await wait(browser, "document.querySelector('#f-itemId')?.options.length === 3", "行程的可选停靠点出现")
        try await require(browser, """
            const form = document.querySelector('#editor');
            form.elements.itemId.value = [...form.elements.itemId.options].find(option => option.textContent.includes('XA123'))?.value ?? '';
            if (!form.elements.itemId.value) return false;
            form.elements.itemId.dispatchEvent(new Event('change',{bubbles:true}));
            form.requestSubmit();
            return true;
            """, "旧足迹关联到指定航班")
        try await wait(browser, "document.getElementById('anchor-rhythm:day')?.querySelector('[data-action=trip]')?.textContent === '合成远行'",
                       "旧足迹链接已写入")
        try await require(browser, """
            document.querySelector('.migration').open = true;
            document.querySelector('[data-action=import]').click();
            return true;
            """, "再次导入合成旧库")
        try await wait(browser, """
            document.querySelector('#toast')?.textContent.includes('新增 0 条') &&
            document.querySelectorAll('.visit').length === 4
            """, "重复移入新增零条，原链接保持")
        try await require(browser, """
            document.getElementById('anchor-rhythm:day').querySelector('[data-action=trip]').click();
            document.querySelector('[data-action=card]').click();
            document.querySelector('#f-shareDate').value='2099-01-03';
            document.querySelector('#f-shareMode').value='review';
            document.querySelector('#f-shareMode').dispatchEvent(new Event('change',{bubbles:true}));
            const preview = document.querySelector('#card-preview').value;
            const accepted = preview.includes('合成市') && !preview.includes('ZXSMOKE123') &&
              !preview.includes('合成会场北门');
            document.querySelector('#dialog [data-action=close-dialog]').click();
            return accepted;
            """, "按日回顾包含旧到访，默认省略敏感字段")
    }

    private static func reopen(_ browser: WKWebView) async throws {
        _ = try await evaluate(browser, "document.documentElement.dataset.smokeBeforeReload='yes'; return true;")
        browser.reload()
        try await wait(browser, "document.documentElement?.dataset.smokeBeforeReload !== 'yes' && !!document.querySelector('.trip-tile')",
                       "重新加载真实 WebKit 页面和本地资料桥")
        try await require(browser, """
            document.querySelector('[data-page=footprints]').click();
            const visit = document.getElementById('anchor-rhythm:day');
            return visit?.querySelector('[data-action=trip]')?.textContent === title &&
                   !!visit.querySelector('[data-action=attachment]');
            """, "重载后旧足迹 ID、照片栏与行程仍在", arguments: ["title": tripTitle])
    }

    private static func inspectPersisted(_ store: LibraryStore, source: URL) throws {
        let library = try store.read()
        guard let trips = library["trips"] as? [JSON], let trip = trips.first(where: { $0["title"] as? String == tripTitle }),
              let items = trip["items"] as? [JSON], items.count == 2,
              let leg = items.first(where: { $0["title"] as? String == flight }),
              let conference = items.first(where: { $0["title"] as? String == meeting }),
              leg["startTime"] as? String == "01:00", conference["startTime"] as? String == "04:00",
              let old = (library["footprints"] as? [JSON])?.first(where: { $0["id"] as? String == "rhythm:day" }),
              old["tripId"] as? String == trip["id"] as? String, old["itemId"] as? String == leg["id"] as? String,
              let attachment = (old["attachments"] as? [JSON])?.first, let name = attachment["name"] as? String,
              let templates = library["checklistTemplates"] as? [JSON], templates.first?["title"] as? String == "合成交通模板" else {
            throw Failure(step: "核对磁盘保存的行程、预约时间、行前清单和旧足迹关联")
        }
        let restored = try store.readableAttachment(attachment)
        let original = source.appendingPathComponent("Photos", isDirectory: true).appendingPathComponent(name)
        guard try Data(contentsOf: restored) == Data(contentsOf: original),
              let image = CGImageSourceCreateWithURL(restored as CFURL, nil),
              let pixels = CGImageSourceCreateImageAtIndex(image, 0, nil), pixels.width == 2, pixels.height == 2 else {
            throw Failure(step: "校验从实际 UI 迁入的旧照片原件与解码")
        }
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("Mac 原生 WKWebView 验证失败：\(message)\n".utf8))
        exit(1)
    }

    private static func wait(_ browser: WKWebView, _ expression: String, _ step: String) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        var detail = ""
        while ContinuousClock.now < deadline {
            do {
                if try await evaluate(browser, "return Boolean(\(expression));") as? Bool == true { return }
            } catch {
                detail = error.localizedDescription
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let notice = (try? await evaluate(browser,
            "return document.querySelector('#dialog[open] .form-error')?.textContent || document.querySelector('#toast')?.textContent || '';")) as? String
        throw Failure(step: step, detail: notice.flatMap { $0.isEmpty ? nil : $0 } ?? detail)
    }

    private static func require(_ browser: WKWebView, _ script: String, _ step: String, arguments: JSON = [:]) async throws {
        guard try await evaluate(browser, script, arguments: arguments) as? Bool == true else { throw Failure(step: step) }
    }

    private static func evaluate(_ browser: WKWebView, _ script: String, arguments: JSON = [:]) async throws -> Any? {
        try await browser.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .page)
    }

    private struct Failure: LocalizedError {
        let step: String
        var detail = ""
        var errorDescription: String? { detail.isEmpty ? step : "\(step)（\(detail)）" }
    }
}
