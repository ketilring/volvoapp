import Toybox.Application;
import Toybox.Background;
import Toybox.Graphics;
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
        if (!(WatchUi has :ViewLoop)) {
            var view = new DetailView();
            return [view, new DetailDelegate(view)];
        }
        var loop = new WatchUi.ViewLoop(new PageFactory(), {:page => 0, :wrap => false, :color => Graphics.COLOR_BLUE});
        return [loop, new WatchUi.ViewLoopDelegate(loop)];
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

// Pages in the ViewLoop (native page dots): Batteri, Klima, Status. Views are kept so state survives paging.
class PageFactory extends WatchUi.ViewLoopFactory {
    private var _views as Array = [null, null, null];
    private var _delegates as Array = [null, null, null];

    function initialize() {
        ViewLoopFactory.initialize();
    }

    function getSize() as Number {
        return 3;
    }

    function getView(page as Number) {
        if (_views[page] == null) {
            if (page == 0) {
                var v = new DetailView();
                _views[0] = v; _delegates[0] = new DetailDelegate(v);
            } else if (page == 1) {
                var v = new ClimateView();
                _views[1] = v; _delegates[1] = new ClimateDelegate(v);
            } else {
                var v = new StatusView();
                _views[2] = v; _delegates[2] = new StatusDelegate(v);
            }
        }
        return [_views[page], _delegates[page]];
    }
}
