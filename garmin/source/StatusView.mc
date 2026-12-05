import Toybox.Application;
import Toybox.Communications;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.System;
import Toybox.Timer;
import Toybox.WatchUi;

// Page 3: lock state and open doors/windows from GET /status. START opens a menu with "Blink".
class StatusView extends WatchUi.View {
    private const MAX_RETRIES = 2;     // a cold proxy may time out the first request
    private const DOORS = {
        "frontLeftDoor" => "venstre fordør", "frontRightDoor" => "høyre fordør",
        "rearLeftDoor" => "venstre bakdør", "rearRightDoor" => "høyre bakdør",
        "tailGate" => "bagasjelokk", "hood" => "panser", "tankLid" => "ladeluke" };
    private const WINDOWS = {
        "frontLeftWindow" => "venstre foran", "frontRightWindow" => "høyre foran",
        "rearLeftWindow" => "venstre bak", "rearRightWindow" => "høyre bak", "sunroof" => "soltak" };

    private var _phase as Symbol = :idle;   // :idle, :loading, :flashing
    private var _error as String? = null;
    private var _note as String? = null;     // "Bilen blinket"
    private var _attempt as Number = 0;
    private var _timer as Timer.Timer? = null;

    function initialize() {
        View.initialize();
    }

    function onShow() as Void {
        if (_phase == :idle) { load(); }
    }

    function onHide() as Void {
        stopTimer();
        if (_phase == :loading) { _phase = :idle; }
    }

    function data() as Dictionary? {
        var d = Application.Storage.getValue("status");
        return d instanceof Dictionary ? d : null;
    }

    function busy() as Boolean {
        return _phase != :idle;
    }

    function load() as Void {
        _phase = :loading;
        _attempt = 0;
        _error = null;
        get();
    }

    function get() as Void {
        WatchUi.requestUpdate();
        Proxy.request("/status", Communications.HTTP_REQUEST_METHOD_GET, {}, false, method(:onGet));
    }

    function onGet(code as Number, body as Dictionary or String or Null) as Void {
        if (_phase != :loading) { return; }
        if (code == 200 && body instanceof Dictionary) {
            Application.Storage.setValue("status", body);
        } else if (_attempt < MAX_RETRIES && SocRequest.retryable(code)) {
            _attempt++;
            stopTimer();
            _timer = new Timer.Timer();
            _timer.start(method(:get), 3000, false);
            WatchUi.requestUpdate();
            return;
        } else {
            _error = Txt.error(code);
        }
        _phase = :idle;
        WatchUi.requestUpdate();
    }

    function openMenu() as Void {
        if (busy()) { return; }
        var menu = new WatchUi.Menu2({:title => "Status"});
        menu.addItem(new WatchUi.MenuItem("Blink", null, :flash, null));
        WatchUi.pushView(menu, new StatusMenuDelegate(self), WatchUi.SLIDE_IMMEDIATE);
    }

    // Synchronous on the proxy: the response arrives when the car has answered. Not retried,
    // so a slow first attempt can't make the car flash twice.
    function flash() as Void {
        _phase = :flashing;
        _error = null;
        _note = null;
        WatchUi.requestUpdate();
        Proxy.request("/flash", Communications.HTTP_REQUEST_METHOD_POST, {}, true, method(:onFlash));
    }

    function onFlash(code as Number, body as Dictionary or String or Null) as Void {
        _phase = :idle;
        if (code == 200) {
            _note = "Bilen blinket";
        } else if (body instanceof Dictionary && body["result"] != null) {
            _error = Proxy.resultError(body["result"]);
        } else {
            _error = Proxy.commandError(code);
        }
        WatchUi.requestUpdate();
    }

    private function stopTimer() as Void {
        if (_timer != null) { _timer.stop(); _timer = null; }
    }

    // "Dør åpen: bagasjelokk" / "Dører åpne: a, b"; null list = unknown.
    private function openText(keys, names as Dictionary, one as String, many as String, closed as String, unknown as String) as String {
        if (!(keys instanceof Array)) { return unknown; }
        if (keys.size() == 0) { return closed; }
        var s = "";
        for (var i = 0; i < keys.size(); i++) {
            var n = names[keys[i]];
            s += (i > 0 ? ", " : "") + (n != null ? n : keys[i]);
        }
        return (keys.size() == 1 ? one : many) + ": " + s;
    }

    // Word-wraps centred text within maxW; returns the y below the last line.
    private function drawWrapped(dc as Graphics.Dc, cx, y, maxW, font, text as String) {
        var lh = dc.getFontHeight(font);
        var line = "";
        var rest = text;
        while (rest.length() > 0) {
            var sp = rest.find(" ");
            var word = sp != null ? rest.substring(0, sp) : rest;
            rest = sp != null ? rest.substring(sp + 1, rest.length()) : "";
            var next = line.equals("") ? word : line + " " + word;
            if (!line.equals("") && dc.getTextWidthInPixels(next, font) > maxW) {
                dc.drawText(cx, y, font, line, Graphics.TEXT_JUSTIFY_CENTER);
                y += lh;
                line = word;
            } else {
                line = next;
            }
        }
        if (!line.equals("")) {
            dc.drawText(cx, y, font, line, Graphics.TEXT_JUSTIFY_CENTER);
            y += lh;
        }
        return y;
    }

    function onUpdate(dc as Graphics.Dc) as Void {
        var w = dc.getWidth();
        var h = dc.getHeight();
        var cx = w / 2;
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
        dc.clear();

        var d = data();
        var tinyH = dc.getFontHeight(Graphics.FONT_TINY);
        var largeH = dc.getFontHeight(Graphics.FONT_LARGE);
        var xtinyH = dc.getFontHeight(Graphics.FONT_XTINY);
        var y = (h * 0.16).toNumber();
        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, y, Graphics.FONT_TINY, "Status", Graphics.TEXT_JUSTIFY_CENTER);
        y += tinyH + tinyH / 4;

        var lock;
        var color = Graphics.COLOR_LT_GRAY;
        if (d == null) {
            lock = _phase == :loading ? "Henter ..." : "Ukjent";
        } else if (d["locked"] == true) {
            lock = "Låst";
            color = Graphics.COLOR_GREEN;
        } else if (d["locked"] == false) {
            lock = "Ulåst";
            color = Graphics.COLOR_ORANGE;
        } else {
            lock = "Lås: ukjent";
        }
        dc.setColor(color, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, y, Graphics.FONT_LARGE, lock, Graphics.TEXT_JUSTIFY_CENTER);
        y += largeH + xtinyH / 3;

        if (d != null) {
            var doors = d["openDoors"];
            var windows = d["openWindows"];
            dc.setColor(doors instanceof Array && doors.size() > 0 ? Graphics.COLOR_ORANGE : Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            y = drawWrapped(dc, cx, y, w * 0.74, Graphics.FONT_XTINY,
                openText(doors, DOORS, "Åpen", "Åpne", "Alle dører lukket", "Dører: ukjent"));
            dc.setColor(windows instanceof Array && windows.size() > 0 ? Graphics.COLOR_ORANGE : Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            y = drawWrapped(dc, cx, y, w * 0.74, Graphics.FONT_XTINY,
                openText(windows, WINDOWS, "Vindu åpent", "Vinduer åpne", "Alle vinduer lukket", "Vinduer: ukjent"));
            if (d["updatedAt"] != null) {
                dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
                dc.drawText(cx, y, Graphics.FONT_XTINY, "Oppdatert " + Txt.when(Txt.parseIso(d["updatedAt"])), Graphics.TEXT_JUSTIFY_CENTER);
            }
        }

        var footer;
        var footColor = Graphics.COLOR_LT_GRAY;
        if (_phase == :flashing) {
            footer = "Blinker ...";
            footColor = Graphics.COLOR_YELLOW;
        } else if (_error != null) {
            footer = _error;
            footColor = Graphics.COLOR_ORANGE;
        } else if (_phase == :loading) {
            footer = _attempt > 0 ? "Vekker proxyen ... (" + (_attempt + 1) + "/" + (MAX_RETRIES + 1) + ")" : "Oppdaterer ...";
        } else if (_note != null) {
            footer = _note;
            footColor = Graphics.COLOR_GREEN;
        } else {
            footer = "START: meny";
        }
        dc.setColor(footColor, Graphics.COLOR_TRANSPARENT);
        Txt.drawFit(dc, cx, h * 0.80, w * 0.72, footer);
        if ($.gNav != null) { $.gNav.draw(dc, 2); }
    }
}

class StatusDelegate extends WatchUi.BehaviorDelegate {
    private var _view as StatusView;

    function initialize(view as StatusView) {
        BehaviorDelegate.initialize();
        _view = view;
    }

    function onSelect() as Boolean {
        _view.openMenu();
        return true;
    }

    function onNextPage() as Boolean { return $.gNav != null ? $.gNav.go(1) : false; }
    function onPreviousPage() as Boolean { return $.gNav != null ? $.gNav.go(-1) : false; }
}

// Native menu: START selects, BACK cancels.
class StatusMenuDelegate extends WatchUi.Menu2InputDelegate {
    private const GUARD_MS = 700;   // ignore a double press on START that opened the menu
    private var _view as StatusView;
    private var _shownAt as Number;

    function initialize(view as StatusView) {
        Menu2InputDelegate.initialize();
        _view = view;
        _shownAt = System.getTimer();
    }

    function onSelect(item as WatchUi.MenuItem) as Void {
        if (System.getTimer() - _shownAt < GUARD_MS) { return; }
        if (item.getId() == :flash) { _view.flash(); }
        WatchUi.popView(WatchUi.SLIDE_IMMEDIATE);
    }

    function onBack() as Void {
        WatchUi.popView(WatchUi.SLIDE_IMMEDIATE);
    }
}
