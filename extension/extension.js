import Clutter from 'gi://Clutter';
import Meta from 'gi://Meta';
import GLib from 'gi://GLib';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';

const NAMES = ['io.github._0xRafie.WindowPresenter', 'window-presenter'];

function isProjector(window) {
    return window?.fullscreen && NAMES.includes(window.get_wm_class());
}

// 1. The projector window cannot do anything with the keys for a slide show, so it gives the keyboard back to the
// window that had it before.
// 2. The overview shrinks every window, also the fullscreen one on the projector, and shows the desktop around it.
// This puts a live copy of the projector picture over that screen for as long as the overview is open.
export default class WindowPresenterExtension extends Extension {
    enable() {
        this._covers = [];
        Main.overview.connectObject(
            'showing', () => this._cover(),
            'hidden', () => this._uncover(), this);
        global.display.connectObject(
            'notify::focus-window', () => this._returnFocus(),
            'in-fullscreen-changed', () => this._returnFocus(), this);
    }

    disable() {
        Main.overview.disconnectObject(this);
        global.display.disconnectObject(this);
        if (this._idle)
            GLib.source_remove(this._idle);
        this._idle = 0;
        this._uncover();
        this._covers = null;
    }

    _returnFocus() {
        const alone = Main.layoutManager.monitors.length < 2; // then it covers everything else, and Esc must work
        if (alone || this._idle || !isProjector(global.display.focus_window))
            return;
        // Not right away: mutter is still busy with the change of focus.
        this._idle = GLib.idle_add(GLib.PRIORITY_DEFAULT, () => {
            this._idle = 0;
            if (isProjector(global.display.focus_window)) {
                const workspace = global.workspace_manager.get_active_workspace();
                const recent = global.display.get_tab_list(Meta.TabList.NORMAL, workspace);
                recent.find(window => !isProjector(window) && !window.minimized)?.focus(global.get_current_time());
            }
            return GLib.SOURCE_REMOVE;
        });
    }

    _cover() {
        this._uncover();
        for (const actor of global.get_window_actors()) {
            const window = actor.meta_window;
            if (!isProjector(window))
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
