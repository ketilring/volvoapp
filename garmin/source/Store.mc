import Toybox.Application;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Time;
import Toybox.Time.Gregorian;

// Persisted state shared by glance and detail view. Only written from the foreground/glance process.
(:glance)
module Store {
    function save(result as Dictionary) as Void {
        if (result["ok"] == true) {
            Application.Storage.setValue("data", result["d"]);
            Application.Storage.setValue("fetched", result["t"]);
            Application.Storage.deleteValue("err");
        } else {
            Application.Storage.setValue("err", result["err"]);
        }
    }

    function data() as Dictionary? {
        var d = Application.Storage.getValue("data");
        return d instanceof Dictionary ? d : null;
    }

    function fetched() as Number? {
        return Application.Storage.getValue("fetched");
    }

    function error() as Number? {
        return Application.Storage.getValue("err");
    }
}

(:glance)
module Txt {
    const MONTHS = ["jan.", "feb.", "mars", "apr.", "mai", "juni", "juli", "aug.", "sep.", "okt.", "nov.", "des."];

    function charging(status) as String {
        if (status == null) { return "Ukjent"; }
        var s = status.toUpper();
        if (s.equals("CHARGING")) { return "Lader"; }
        if (s.equals("SCHEDULED")) { return "Planlagt lading"; }
        if (s.equals("DONE")) { return "Ferdig ladet"; }
        if (s.equals("IDLE")) { return "Lader ikke"; }
        if (s.equals("DISCHARGING")) { return "Utlader"; }
        if (s.equals("FAULT") || s.equals("ERROR")) { return "Ladefeil"; }
        return "Ukjent";
    }

    function isCharging(d as Dictionary?) as Boolean {
        if (d == null || d["charging"] == null) { return false; }
        return d["charging"].toUpper().equals("CHARGING");
    }

    function connected(c) as String {
        if (c == true) { return "Kabel tilkoblet"; }
        if (c == false) { return "Ikke tilkoblet"; }
        return "";
    }

    function error(code) as String {
        if (code == null) { return ""; }
        switch (code) {
            case 0: return "Ikke konfigurert";
            case 401: return "Feil API-nøkkel (401)";
            case 404: return "Feil proxy-URL (404)";
            case 429: return "For mange forespørsler (429)";
            case 502: return "Volvo-API-et svarer ikke (502)";
            case 503:
            case 504: return "Proxyen starter, prøv igjen (" + code + ")";
            case -104: return "Ingen telefon (Bluetooth)";
            case -2:
            case -3: return "Tidsavbrudd mot telefonen (" + code + ")";
            case -4: return "Ingen data fra telefonen (-4)";
            case -1:
            case -5:
            case -101:
            case -102:
            case -103: return "Bluetooth-feil (" + code + ")";
            case -300: return "Tidsavbrudd mot proxyen (-300)";
            case -1004: return "Forbindelsen ble brutt (-1004)";
            case -1001: return "Proxyen krever HTTPS (-1001)";
            case -400:
            case -401:
            case -1002: return "Ugyldig svar fra proxyen (" + code + ")";
            case -402:
            case -403: return "For stort svar (" + code + ")";
        }
        if (code >= 500) { return "Proxyfeil (" + code + ")"; }
        return "Feil (" + code + ")";
    }

    // "kl. 16:28" today, otherwise "5. des. kl. 16:28".
    function when(epoch as Number?) as String {
        if (epoch == null) { return ""; }
        var m = new Time.Moment(epoch);
        var i = Gregorian.info(m, Time.FORMAT_SHORT);
        var today = Gregorian.info(Time.now(), Time.FORMAT_SHORT);
        var hm = "kl. " + i.hour.format("%02d") + ":" + i.min.format("%02d");
        if (i.year == today.year && i.month == today.month && i.day == today.day) {
            return hm;
        }
        return i.day + ". " + MONTHS[(i.month as Number) - 1] + " " + hm;
    }

    // Parses "2026-12-05T15:28:15+00:00", "...Z" or with fractional seconds into epoch seconds (UTC).
    function parseIso(s) as Number? {
        if (s == null || !(s instanceof String) || s.length() < 19) { return null; }
        var y = s.substring(0, 4).toNumber();
        var mo = s.substring(5, 7).toNumber();
        var d = s.substring(8, 10).toNumber();
        var h = s.substring(11, 13).toNumber();
        var mi = s.substring(14, 16).toNumber();
        var se = s.substring(17, 19).toNumber();
        if (y == null || mo == null || d == null || h == null || mi == null || se == null) { return null; }
        var m = Gregorian.moment({ :year => y, :month => mo, :day => d, :hour => h, :minute => mi, :second => se });
        var epoch = m.value();
        // Timezone offset after optional fraction: find last '+' or '-' beyond the date part.
        var tz = s.substring(19, s.length());
        var plus = tz.find("+");
        var minus = tz.find("-");
        var idx = plus != null ? plus : minus;
        if (idx != null && tz.length() >= idx + 6) {
            var oh = tz.substring(idx + 1, idx + 3).toNumber();
            var om = tz.substring(idx + 4, idx + 6).toNumber();
            if (oh != null && om != null) {
                var off = oh * 3600 + om * 60;
                epoch = plus != null ? epoch - off : epoch + off;
            }
        }
        return epoch;
    }

    function levelColor(soc) as Number {
        if (soc == null) { return Graphics.COLOR_DK_GRAY; }
        if (soc < 20) { return Graphics.COLOR_RED; }
        if (soc < 50) { return Graphics.COLOR_YELLOW; }
        return Graphics.COLOR_GREEN;
    }

    // "1,2 °C" / "-3,4 °C" (Norwegian decimal comma).
    function temp(t) as String {
        var s = t.toFloat().format("%.1f");
        var dot = s.find(".");
        if (dot != null) { s = s.substring(0, dot) + "," + s.substring(dot + 1, s.length()); }
        if (s.equals("-0,0")) { s = "0,0"; }
        return s + " °C";
    }

    // SoC bar with a white target marker; optionally the target value in small text right under the marker.
    function drawBar(dc as Graphics.Dc, barY, soc, target, label as Boolean) as Void {
        var w = dc.getWidth();
        var barW = w * 0.64;
        var barX = w / 2 - barW / 2;
        var barH = 8;
        dc.setColor(Graphics.COLOR_DK_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.fillRectangle(barX, barY, barW, barH);
        if (soc == null) { return; }
        dc.setColor(levelColor(soc), Graphics.COLOR_TRANSPARENT);
        dc.fillRectangle(barX, barY, barW * soc / 100, barH);
        if (target != null) {
            var mx = barX + barW * target / 100;
            dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
            dc.fillRectangle(mx - 1, barY - 4, 3, barH + 8);
            if (label) {
                dc.drawText(mx, barY + barH + 4, Graphics.FONT_XTINY, target.format("%d") + "%", Graphics.TEXT_JUSTIFY_CENTER);
            }
        }
    }

    // Header title and bottom status line sit at the same y on every page.
    const HEADER_Y = 0.10;
    const FOOTER_Y = 0.80;
    const SOC_Y = 0.19;

    function drawHeader(dc as Graphics.Dc, text as String) as Void {
        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(dc.getWidth() / 2, dc.getHeight() * HEADER_Y, Graphics.FONT_TINY, text, Graphics.TEXT_JUSTIFY_CENTER);
    }

    function drawFooter(dc as Graphics.Dc, color, text as String) as Void {
        dc.setColor(color, Graphics.COLOR_TRANSPARENT);
        drawFit(dc, dc.getWidth() / 2, dc.getHeight() * FOOTER_Y, dc.getWidth() * 0.72, text);
    }

    // Draws centered text, wrapping once at a space if it is wider than maxW (round screen).
    function drawFit(dc as Graphics.Dc, cx, y, maxW, text as String) as Void {
        var f = Graphics.FONT_XTINY;
        if (dc.getTextWidthInPixels(text, f) <= maxW) {
            dc.drawText(cx, y, f, text, Graphics.TEXT_JUSTIFY_CENTER);
            return;
        }
        var cut = text.length() / 2;
        var s = text.substring(cut, text.length()).find(" ");
        var i = s != null ? cut + s : cut;
        var skip = s != null ? 1 : 0;
        var lh = dc.getFontHeight(f);
        dc.drawText(cx, y - lh / 4, f, text.substring(0, i), Graphics.TEXT_JUSTIFY_CENTER);
        dc.drawText(cx, y - lh / 4 + lh, f, text.substring(i + skip, text.length()), Graphics.TEXT_JUSTIFY_CENTER);
    }
}
