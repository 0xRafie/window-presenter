import Clutter from 'gi://Clutter';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';

const NAMES = ['io.github._0xRafie.WindowPresenter', 'window-presenter'];

// The overview shrinks every window, also the fullscreen one on the projector, and shows the desktop around it.
// This puts a live copy of the projector picture over that screen for as long as the overview is open.
export default class WindowPresenterExtension extends Extension {
    enable() {
        this._covers = [];
        Main.overview.connectObject(
            'showing', () => this._cover(),
            'hidden', () => this._uncover(), this);
    }

    disable() {
        Main.overview.disconnectObject(this);
        this._uncover();
        this._covers = null;
    }

    _cover() {
        this._uncover();
        for (const actor of global.get_window_actors()) {
            const window = actor.meta_window;
            if (!window.fullscreen || !NAMES.includes(window.get_wm_class()))
                continue;
            const {x, y, width, height} = Main.layoutManager.monitors[window.get_monitor()];
            const cover = new Clutter.Actor({x, y, width, height, clip_to_allocation: true});
            cover.add_child(new Clutter.Clone({source: actor, width, height}));
            Main.layoutManager.addTopChrome(cover);
            actor.connectObject('destroy', () => this._uncover(), this);
            this._covers.push({cover, actor});
        }
    }

    _uncover() {
        for (const {cover, actor} of this._covers.splice(0)) {
            actor.disconnectObject(this);
            cover.destroy();
        }
    }
}
