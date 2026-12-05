import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Time;
import Toybox.WatchUi;

// Glance row: "XC40" label, "78 %" plus charging status, and a level bar along the bottom.
(:glance)
class SocGlanceView extends WatchUi.GlanceView {
    function initialize() {
        GlanceView.initialize();
    }

    function onUpdate(dc as Graphics.Dc) as Void {
        var w = dc.getWidth();
        var h = dc.getHeight();
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
        dc.clear();

        var d = Store.data();
        var soc = d != null ? d["soc"] : null;
        var fetched = Store.fetched();
        var old = fetched == null || Time.now().value() - fetched > 3600;

        var label = "XC40";
        if (d != null && old) {
            label += " · " + Txt.when(fetched);
        }
        dc.setColor(Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(0, 0, Graphics.FONT_GLANCE, label, Graphics.TEXT_JUSTIFY_LEFT);

        var labelH = dc.getFontHeight(Graphics.FONT_GLANCE);
        var valueText = soc != null ? soc.format("%d") + " %" : "--";
        dc.setColor(Graphics.COLOR_WHITE, Graphics.COLOR_TRANSPARENT);
        dc.drawText(0, labelH - 2, Graphics.FONT_GLANCE_NUMBER, valueText, Graphics.TEXT_JUSTIFY_LEFT);

        var valueW = dc.getTextWidthInPixels(valueText, Graphics.FONT_GLANCE_NUMBER);
        var status = d != null ? Txt.charging(d["charging"]) : (Store.error() != null ? Txt.error(Store.error()) : "Ingen data");
        var numH = dc.getFontHeight(Graphics.FONT_GLANCE_NUMBER);
        var smallH = dc.getFontHeight(Graphics.FONT_GLANCE);
        dc.setColor(Txt.isCharging(d) ? Graphics.COLOR_YELLOW : Graphics.COLOR_LT_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.drawText(valueW + 8, labelH - 2 + numH - smallH - 2, Graphics.FONT_GLANCE, status, Graphics.TEXT_JUSTIFY_LEFT);

        var barH = 4;
        var barY = h - barH - 1;
        dc.setColor(Graphics.COLOR_DK_GRAY, Graphics.COLOR_TRANSPARENT);
        dc.fillRectangle(0, barY, w, barH);
        if (soc != null) {
            dc.setColor(Txt.levelColor(soc), Graphics.COLOR_TRANSPARENT);
            dc.fillRectangle(0, barY, w * soc / 100, barH);
        }
    }
}
