import Toybox.Application;
import Toybox.Background;
import Toybox.Lang;
import Toybox.System;
import Toybox.Time;
import Toybox.WatchUi;

(:background)
class VolvoSocApp extends Application.AppBase {
    function initialize() {
        AppBase.initialize();
    }

    function getInitialView() {
        registerBackground();
        var view = new DetailView();
        return [view, new DetailDelegate(view)];
    }

    (:glance)
    function getGlanceView() {
        registerBackground();
        return [new SocGlanceView()];
    }

    function getServiceDelegate() {
        return [new SocServiceDelegate()];
    }

    // Called in the foreground/glance process with the result the background service passed to Background.exit().
    (:glance)
    function onBackgroundData(data) {
        if (data instanceof Dictionary) {
            Store.save(data);
        }
        WatchUi.requestUpdate();
    }

    (:glance)
    function registerBackground() as Void {
        if (Background.getTemporalEventRegisteredTime() == null) {
            Background.registerForTemporalEvent(new Time.Duration(15 * 60));
        }
    }
}
