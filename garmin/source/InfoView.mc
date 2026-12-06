import Toybox.Application;
import Toybox.Communications;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Time;
import Toybox.Timer;
import Toybox.WatchUi;

// Page 4: car model, VIN, last contact with the car (Volvo's timestamp) and version numbers from GET /info.
class InfoView extends WatchUi.View {
    private const APP_VERSION = "1.4";
    private const MAX_RETRIES = 2;

    private var _phase as Symbol = :idle;   // :idle, :loading
    private var _error as String? = null;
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
        var d = Application.Storage.getValue("info");
        return d instanceof Dictionary ? d : null;
    }

    function load() as Void {
        _phase = :loading;
        _attempt = 0;
        _error = null;
        get();
    }

    function get() as Void {
        WatchUi.requestUpdate();
        Proxy.request("/info", Communications.HTTP_REQUEST_METHOD_GET, {}, false, method(:onGet));
    }

    function onGet(code as Number, body as Dictionary or String or Null) as Void {
        if (_phase != :loading) { return; }
        if (code == 200 && body instanceof Dictionary) {
            Application.Storage.setValue("info", body);
            Application.Storage.setValue("infoFetched", Time.now().value());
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

    private function stopTimer() as Void {
        if (_timer != null) { _timer.stop(); _timer = null; }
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

        Txt.drawHeader(dc, "Info");
        var tinyH = dc.getFontHeight(Graphics.FONT_TINY);
        var xtinyH = dc.getFontHeight(Graphics.FONT_XTINY);
        var y = (h * 0.16).toNumber() + tinyH + tinyH / 4;
        var maxW = w * 0.74;

        var d = data();
        if (d == null) {
            dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
            dc.drawText(cx, y, Graphics.FONT_SMALL, _phase == :loading ? "Henter ..." : "Ingen data", Graphics.TEXT_JUSTIFY_CENTER);
        } else {
            var model = d["model"];
            if (model != null) {
                dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
                y = drawWrapped(dc, cx, y, maxW, Graphics.FONT_TINY, model);
            }
            var vin = d["vin"];
            if (vin != null) {
                dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
                dc.drawText(cx, y, Graphics.FONT_XTINY, vin, Graphics.TEXT_JUSTIFY_CENTER);
                y += xtinyH;
            }
            var lat = d["lat"];
            var lon = d["lon"];
            if (lat != null && lon != null) {
                dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
                dc.drawText(cx, y, Graphics.FONT_XTINY, lat.toFloat().format("%.5f") + ", " + lon.toFloat().format("%.5f"), Graphics.TEXT_JUSTIFY_CENTER);
                y += xtinyH;
            }
            var upd = Txt.parseIso(d["updatedAt"]);
            if (upd != null) {
                dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
                dc.drawText(cx, y, Graphics.FONT_XTINY, Txt.when(upd), Graphics.TEXT_JUSTIFY_CENTER);
                y += xtinyH;
            }
            y += xtinyH / 6;
            dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
            var versions = "App " + APP_VERSION;
            if (d["proxyVersion"] != null) { versions += ", proxy " + d["proxyVersion"]; }
            y = drawWrapped(dc, cx, y, maxW, Graphics.FONT_XTINY, versions);
            if (d["api"] != null) { y = drawWrapped(dc, cx, y, w * 0.8, Graphics.FONT_XTINY, "API: " + d["api"]); }
        }

        var footer;
        var footColor = Graphics.COLOR_LT_GRAY;
        if (_error != null) {
            footer = _error;
            footColor = Graphics.COLOR_ORANGE;
        } else if (_phase == :loading) {
            footer = _attempt > 0 ? "Vekker proxyen ... (" + (_attempt + 1) + "/" + (MAX_RETRIES + 1) + ")" : "Oppdaterer ...";
        } else {
            var f = Application.Storage.getValue("infoFetched");
            footer = f != null ? "Hentet " + Txt.when(f) : "";
        }
        Txt.drawFooter(dc, footColor, footer);
    }
}
