#!/usr/bin/env python3
"""PR #1 review fixes for the settings window, tested without a display:
Gtk is stubbed with just enough widget behaviour for the logic under
test (page-scoped refresh, tab translation, start-input choices,
stdin steps, timeout preservation, the single-instance request, and
first-run's saved language).

Run: python3 Linux/Settings/test_settings_review.py
"""

import importlib.util
import json
import os
import pathlib
import sys
import tempfile
import types
import unittest

HERE = pathlib.Path(__file__).resolve().parent


# -- a minimal Gtk stand-in -------------------------------------------------

class Widget:
    def __init__(self, label=None, **_kw):
        self._text = label or ""
        self._children = []

    def get_children(self):
        return list(self._children)

    def get_text(self):
        return self._text

    def set_text(self, text):
        self._text = text

    def set_label(self, text):
        self._text = text

    def get_label(self):
        return self._text

    def set_halign(self, align):
        self.halign = align

    def set_valign(self, align):
        self.valign = align

    def set_hexpand(self, expand):
        self.hexpand = expand

    def set_sensitive(self, sensitive):
        self.sensitive = sensitive

    def set_line_wrap(self, _wrap):
        pass

    def set_no_show_all(self, _flag):
        pass

    def show(self):
        self.shown = True

    def hide(self):
        self.shown = False


class Label(Widget):
    pass


class Frame(Widget):
    pass


class Window(Widget):
    def get_title(self):
        return self._text

    def set_title(self, text):
        self._text = text

    def get_focus(self):
        return getattr(self, "_focus", None)


class Dialog(Widget):
    pass


class Entry(Widget):
    """A GtkEntry stand-in with the editable behaviour the window
    relies on: text (the real text, even when visibility is off for a
    password field), cursor position and selection in characters, and
    `delete_text`. `get_selection_bounds` answers () with no selection
    and (start, end) with one, as PyGObject does."""

    def __init__(self, label=None, **_kw):
        super().__init__(label)
        self._position = len(self._text)
        self._selection = None
        self._visibility = True
        self._editable = True
        self.emitted = []

    def set_text(self, text):
        super().set_text(text)
        self._position = len(text)
        self._selection = None

    def get_placeholder_text(self):
        return getattr(self, "_placeholder", "")

    def set_placeholder_text(self, text):
        self._placeholder = text

    def get_position(self):
        return self._position

    def set_position(self, position):
        if position < 0:
            position = len(self._text)
        self._position = min(position, len(self._text))
        self._selection = None

    def select_region(self, start, end):
        if end < 0:
            end = len(self._text)
        self._selection = (min(start, end), max(start, end)) \
            if start != end else None
        self._position = end

    def get_selection_bounds(self):
        return self._selection or ()

    def delete_text(self, start, end):
        if end < 0:
            end = len(self._text)
        self._text = self._text[:start] + self._text[end:]
        if self._position >= end:
            self._position -= end - start
        elif self._position > start:
            self._position = start
        self._selection = None

    def set_visibility(self, visibility):
        self._visibility = visibility

    def get_visibility(self):
        return self._visibility

    def set_editable(self, editable):
        self._editable = editable

    def get_editable(self):
        return self._editable

    def emit(self, signal, *args):
        self.emitted = getattr(self, "emitted", []) + [(signal,) + args]


class TextIter:
    def __init__(self, offset):
        self._offset = offset

    def get_offset(self):
        return self._offset


class TextBuffer:
    """A GtkTextBuffer stand-in: text, cursor and selection in
    character offsets, iters carrying just their offset."""

    def __init__(self):
        self._text = ""
        self._cursor = 0
        self._selection = None

    def set_text(self, text):
        self._text = text
        self._cursor = 0
        self._selection = None

    def get_start_iter(self):
        return TextIter(0)

    def get_end_iter(self):
        return TextIter(len(self._text))

    def get_bounds(self):
        return self.get_start_iter(), self.get_end_iter()

    def get_text(self, start, end, _include_hidden=True):
        return self._text[start.get_offset():end.get_offset()]

    def get_iter_at_offset(self, offset):
        return TextIter(max(0, min(offset, len(self._text))))

    def get_insert(self):
        return "insert"

    def get_iter_at_mark(self, _mark):
        return TextIter(self._cursor)

    def place_cursor(self, where):
        self._cursor = where.get_offset()
        self._selection = None

    def select_range(self, insert, bound):
        start, end = sorted((insert.get_offset(), bound.get_offset()))
        self._selection = (start, end) if start != end else None
        self._cursor = insert.get_offset()

    def get_selection_bounds(self):
        if self._selection is None:
            return ()
        return TextIter(self._selection[0]), TextIter(self._selection[1])

    def delete(self, start, end):
        first, last = start.get_offset(), end.get_offset()
        self._text = self._text[:first] + self._text[last:]
        if self._cursor >= last:
            self._cursor -= last - first
        elif self._cursor > first:
            self._cursor = first
        self._selection = None


class TextView(Widget):
    def __init__(self, label=None, **_kw):
        super().__init__(label)
        self._buffer = TextBuffer()
        self._editable = True
        self.emitted = []

    def get_buffer(self):
        return self._buffer

    def set_editable(self, editable):
        self._editable = editable

    def get_editable(self):
        return self._editable

    def emit(self, signal, *args):
        self.emitted = getattr(self, "emitted", []) + [(signal,) + args]


class ComboBoxText(Widget):
    def __init__(self):
        super().__init__()
        self.rows = []
        self.active = None

    def remove_all(self):
        self.rows = []
        self.active = None

    def append(self, ident, text):
        self.rows.append((ident, text))

    def set_active_id(self, ident):
        self.active = ident if any(r[0] == ident for r in self.rows) else None
        return self.active is not None

    def get_active_id(self):
        return self.active

    def get_active_text(self):
        return next((t for i, t in self.rows if i == self.active), None)

    def get_model(self):
        return None

    def get_child(self):
        return None


class Notebook(Widget):
    def __init__(self):
        super().__init__()
        self.pages = []  # (page, tab label, menu label)

    def append_page(self, page, label):
        self.pages.append((page, label, None))

    def get_n_pages(self):
        return len(self.pages)

    def get_nth_page(self, index):
        return self.pages[index][0]

    def get_tab_label(self, page):
        return next(t for p, t, _m in self.pages if p is page)

    def get_menu_label(self, page):
        return next(m for p, _t, m in self.pages if p is page)

    def get_children(self):
        return [p for p, _t, _m in self.pages]


class Check:
    def __init__(self, active=False):
        self.active = active
        self.label = ""

    def get_active(self):
        return self.active

    def set_active(self, active):
        self.active = active

    def set_label(self, label):
        self.label = label


class Switch(Check):
    pass


class GtkSwitch(Widget):
    """The window's own switch construction (`make_switch`), alignment recorded."""

    def __init__(self):
        super().__init__()
        self.active = False
        self.halign = self.valign = self.hexpand = None

    def get_active(self):
        return self.active

    def set_active(self, active):
        self.active = active


class Spin:
    def __init__(self, value):
        self.value = value

    def get_value(self):
        return self.value


def install_gtk_stub():
    gi = types.ModuleType("gi")
    gi.require_version = lambda *_a: None
    repository = types.ModuleType("gi.repository")
    gtk = types.SimpleNamespace(
        Label=Label, Frame=Frame, Window=Window, Dialog=Dialog, Entry=Entry,
        TextView=TextView,
        ComboBoxText=ComboBoxText, Notebook=Notebook, Switch=GtkSwitch,
        Align=types.SimpleNamespace(START="start", CENTER="center", END="end"))
    glib = types.SimpleNamespace(timeout_add=lambda *_a: 1,
                                 idle_add=lambda fn: fn())
    gdk = types.SimpleNamespace(
        KEY_q=0x71, KEY_Q=0x51, KEY_w=0x77, KEY_W=0x57,
        ModifierType=types.SimpleNamespace(CONTROL_MASK=4, SHIFT_MASK=1,
                                           MOD1_MASK=8, SUPER_MASK=1 << 26))
    repository.Gtk = gtk
    repository.GLib = glib
    repository.Gdk = gdk
    gi.repository = repository
    sys.modules["gi"] = gi
    sys.modules["gi.repository"] = repository


def load_module(name, filename):
    spec = importlib.util.spec_from_loader(
        name, loader=None)
    module = importlib.util.module_from_spec(spec)
    module.__file__ = str(HERE / filename)
    code = compile((HERE / filename).read_text(), str(HERE / filename), "exec")
    exec(code, module.__dict__)
    return module


install_gtk_stub()
settings = load_module("allinoneime_settings", "allinoneime-settings")


def bare_window():
    window = settings.SettingsWindow.__new__(settings.SettingsWindow)
    window.data = settings.normalize_data({})
    window.chinese = False
    window._refreshing = False
    window._refresh_pending = None
    window.messages = []
    window.say = lambda msg, failed=False: window.messages.append((msg, failed))
    return window


class TabTranslationTest(unittest.TestCase):
    def test_tab_labels_translate_and_back(self):  # #32
        notebook = Notebook()
        for name in ("General", "Dictionary", "More"):
            notebook.append_page(Widget(), Label(label=name))
        settings.translate_tree(notebook, to_chinese=True)
        self.assertEqual([t.get_text() for _p, t, _m in notebook.pages],
                         ["通用", "词典", "更多"])
        settings.translate_tree(notebook, to_chinese=False)
        self.assertEqual([t.get_text() for _p, t, _m in notebook.pages],
                         ["General", "Dictionary", "More"])


class RefreshScopeTest(unittest.TestCase):
    def test_save_refresh_refills_only_its_page(self):  # #22
        window = bare_window()
        filled = []
        for page in settings.PAGES:
            setattr(window, "fill_" + page,
                    (lambda p: lambda: filled.append(p))(page))
        window.apply_language = lambda: None
        window.run_async = lambda args, done=None, **_kw: done(True, "{}", "")
        window.refresh(pages=["more"])
        self.assertEqual(filled, ["more"])
        filled.clear()
        window.refresh()
        self.assertEqual(filled, settings.PAGES)

    def test_queued_refreshes_merge_pages(self):  # #22
        window = bare_window()
        filled = []
        for page in settings.PAGES:
            setattr(window, "fill_" + page,
                    (lambda p: lambda: filled.append(p))(page))
        window.apply_language = lambda: None
        callbacks = []
        window.run_async = lambda args, done=None, **_kw: callbacks.append(done)
        window.refresh(pages=["ai"])
        window.refresh(pages=["more"])   # queued while the first runs
        callbacks.pop(0)(True, "{}", "")  # first lands, queued one starts
        callbacks.pop(0)(True, "{}", "")
        self.assertEqual(filled, ["ai", "more"])


class StartInputTest(unittest.TestCase):
    def window_with_languages(self, ui_language):
        window = bare_window()
        window.data["uiLanguage"] = ui_language
        window.data["languages"] = [
            {"code": "zh", "name": "中文", "nameZh": "中文", "nameEn": "Chinese"},
            {"code": "en", "name": "英文", "nameZh": "英文", "nameEn": "English"},
            {"code": "fr", "name": "法文", "nameZh": "法文", "nameEn": "French"},
        ]
        window.data["inputLanguages"] = ["zh", "en"]
        window.language_checks = {"zh": Check(True), "en": Check(True),
                                  "fr": Check(False)}
        window.default_combo = ComboBoxText()
        return window

    def test_only_checked_languages_offered(self):  # #25
        window = self.window_with_languages("en")
        window.fill_start_input("fr")  # unchecked pick cannot stand
        self.assertEqual([r[0] for r in window.default_combo.rows], ["zh", "en"])
        self.assertEqual(window.default_combo.get_active_id(), "zh")

    def test_names_follow_interface_language(self):  # #34
        window = self.window_with_languages("en")
        window.fill_start_input("en")
        self.assertEqual(window.default_combo.rows,
                         [("zh", "Chinese"), ("en", "English")])
        window = self.window_with_languages("zh")
        window.fill_start_input("en")
        self.assertEqual(window.default_combo.rows,
                         [("zh", "中文"), ("en", "英文")])


class AgentSaveTest(unittest.TestCase):
    def test_agent_save_leaves_redaction_words_and_uses_stdin(self):  # #23 #31
        window = bare_window()
        window.agent_combo = ComboBoxText()
        window.agent_combo.append("custom", "custom")
        window.agent_combo.set_active_id("custom")
        window.agent_command = Entry()
        window.agent_command.set_text("muse --token hunter2")
        window.data["agent"]["command"] = ""
        window.claude_bg_switch = Switch(False)
        window.agent_page_switch = Switch(False)
        saved = []
        window.save_steps = lambda steps, **kw: saved.append((steps, kw))
        window.on_save_agent(None)
        steps, kw = saved[0]
        self.assertEqual(kw.get("page"), "commands")
        self.assertNotIn("redaction-words", [s[0][0] if isinstance(s, tuple)
                                             else s[0] for s in steps])
        agent_step = next(s for s in steps if isinstance(s, tuple))
        self.assertEqual(agent_step, (["agent-command", "-"],
                                      "muse --token hunter2"))


class AiStepsTest(unittest.TestCase):
    def test_base_url_goes_on_stdin_not_argv(self):  # #31
        window = bare_window()
        window.data["provider"] = "openai"
        window.data["providers"] = [{
            "name": "openai", "displayName": "OpenAI", "keyed": True,
            "model": "", "modelIsSet": False, "defaultModel": "",
            "baseURL": "https://old.example", "baseURLIsSet": True,
            "defaultBaseURL": "", "keyState": "none"}]
        window.provider_combo = ComboBoxText()
        window.provider_combo.append("openai", "openai")
        window.provider_combo.set_active_id("openai")
        window.edit_combo = ComboBoxText()
        window.edit_combo.append("openai", "openai")
        window.edit_combo.set_active_id("openai")
        window.model_entry = Entry()
        window.base_entry = Entry()
        window.base_entry.set_text("https://gw.example/secret-token")
        window.aws_profile_combo = ComboBoxText()
        window.aws_profile_combo.append("default", "default")
        window.aws_profile_combo.set_active_id("default")
        window.backend_radios = {}
        window.autocomplete_switch = Switch(False)
        steps = window.ai_steps()
        base_step = next(s for s in steps if isinstance(s, tuple))
        self.assertEqual(base_step, (["base-url-for", "openai", "-"],
                                     "https://gw.example/secret-token"))
        for step in steps:
            args = step[0] if isinstance(step, tuple) else step
            self.assertNotIn("secret-token", " ".join(args))


class MoreSaveValidationTest(unittest.TestCase):
    def window_with_rate(self, rate):
        window = bare_window()
        window.style_checks = {}
        window.voice_limit = ComboBoxText()
        window.voice_limit.append("10", "10 min")
        window.voice_limit.set_active_id("10")
        window.data["voice"]["limitChoices"] = [10]
        window.typeout_rate = Spin(rate)
        window.suggestions_insert = ComboBoxText()
        window.suggestions_insert.append("default", "default")
        window.suggestions_insert.set_active_id("default")
        window.voice_switch = Switch(False)
        window.improve_switch = Switch(False)
        window.redaction_switch = Switch(False)
        window.learn_switch = Switch(False)
        window.install_id_switch = Switch(False)
        window.remember_switch = Switch(False)
        window.suggestions_switch = Switch(False)
        window.typeout_switch = Switch(False)
        window.typeout_varies = Switch(False)
        window.typeout_mistakes = Switch(False)
        window.updates_switch = Switch(False)
        window.notify_switch = Switch(False)
        window.detector_checks = {}
        window.redaction_words = Entry()
        window.saved = []
        window.save_steps = lambda steps, **kw: window.saved.append(steps)
        return window

    def test_rate_above_cli_bound_refused_before_any_step(self):  # #24
        window = self.window_with_rate(50)
        window.on_save_more(None)
        self.assertEqual(window.saved, [])
        self.assertTrue(window.messages and window.messages[-1][1])

    def test_rate_at_cli_bounds_saves(self):  # #24
        for rate in (1 / 6, 40):
            window = self.window_with_rate(rate)
            window.on_save_more(None)
            self.assertEqual(len(window.saved), 1, rate)

    def test_spin_range_matches_cli(self):  # #24
        source = (HERE / "allinoneime-settings").read_text()
        self.assertIn("self.typeout_rate.set_range(1 / 6, 40)", source)


class TimeoutPreservationTest(unittest.TestCase):
    def editor(self, saved, touched):
        editor = settings.CommandEditor.__new__(settings.CommandEditor)
        editor.original = {"name": "x", "type": "run",
                           "timeoutSeconds": saved}
        editor._timeout_touched = touched
        editor.timeout_spin = Spin(min(max(saved or 10, 1), 120))
        return editor

    def test_untouched_out_of_range_timeout_kept(self):  # S2
        editor = self.editor(300, touched=False)
        command = dict(editor.original)
        editor.apply_timeout(command)
        self.assertEqual(command["timeoutSeconds"], 300)

    def test_touched_timeout_writes_field(self):  # S2
        editor = self.editor(300, touched=True)
        command = dict(editor.original)
        editor.apply_timeout(command)
        self.assertEqual(command["timeoutSeconds"], 120)


class FirstRunLaunchTest(unittest.TestCase):
    def test_non_executable_firstrun_does_not_crash(self):  # #33
        with tempfile.TemporaryDirectory() as tmp:
            program = pathlib.Path(tmp) / "allinoneime-firstrun"
            program.write_text("#!/bin/sh\n")
            program.chmod(0o644)
            window = bare_window()
            old_file = settings.__file__
            settings.__file__ = str(pathlib.Path(tmp) / "allinoneime-settings")
            try:
                window.open_first_run()  # must not raise
            finally:
                settings.__file__ = old_file
            self.assertTrue(window.messages and window.messages[-1][1])


class InstanceRequestTest(unittest.TestCase):
    def test_signal_and_take_round_trip(self):  # #21
        with tempfile.TemporaryDirectory() as tmp:
            old = os.environ.get("XDG_RUNTIME_DIR")
            os.environ["XDG_RUNTIME_DIR"] = tmp
            try:
                self.assertIsNone(settings.take_instance_request())
                settings.signal_running_instance("ai")
                self.assertEqual(settings.take_instance_request(), "ai")
                self.assertIsNone(settings.take_instance_request())
                settings.signal_running_instance(None)
                self.assertEqual(settings.take_instance_request(), "")
                settings.signal_running_instance("bogus")
                self.assertEqual(settings.take_instance_request(), "")
            finally:
                if old is None:
                    os.environ.pop("XDG_RUNTIME_DIR", None)
                else:
                    os.environ["XDG_RUNTIME_DIR"] = old


class FirstRunLanguageTest(unittest.TestCase):
    def load_firstrun(self, saved, lang):
        with tempfile.TemporaryDirectory() as tmp:
            tool = pathlib.Path(tmp) / "allinoneime-config"
            tool.write_text("#!/bin/sh\necho 'interface language: %s'\n" % saved)
            tool.chmod(0o755)
            old = {k: os.environ.get(k)
                   for k in ("AIOIME_CONFIG", "LANG", "LC_ALL", "LC_MESSAGES")}
            os.environ["AIOIME_CONFIG"] = str(tool)
            os.environ["LANG"] = lang
            os.environ.pop("LC_ALL", None)
            os.environ.pop("LC_MESSAGES", None)
            try:
                module = load_module("allinoneime_firstrun",
                                     "allinoneime-firstrun")
                return module._is_chinese()
            finally:
                for key, value in old.items():
                    if value is None:
                        os.environ.pop(key, None)
                    else:
                        os.environ[key] = value

    def test_saved_language_beats_locale(self):  # S1
        self.assertTrue(self.load_firstrun("zh", "en_US.UTF-8"))
        self.assertFalse(self.load_firstrun("en", "zh_CN.UTF-8"))
        self.assertTrue(self.load_firstrun("system", "zh_CN.UTF-8"))


class TestConnectionTimeoutTest(unittest.TestCase):
    def test_window_waits_past_cli_bound(self):  # S3
        source = (HERE / "allinoneime-settings").read_text()
        self.assertIn('self.run_long(["test-connection"], done, timeout=320)',
                      source)


class SwitchLayoutTest(unittest.TestCase):
    def test_switch_is_natural_width_not_filling(self):  # #9 blue bar
        switch = settings.make_switch()
        self.assertEqual(switch.halign, "start")
        self.assertEqual(switch.valign, "center")
        self.assertFalse(switch.hexpand)

    def test_every_switch_goes_through_make_switch(self):  # #9
        source = (HERE / "allinoneime-settings").read_text()
        # The one bare construction left is inside make_switch itself.
        self.assertEqual(source.count("Gtk.Switch()"), 1)
        self.assertGreaterEqual(source.count("= make_switch()"), 20)


class DumpErrorBannerTest(unittest.TestCase):
    def test_banner_names_file_detail_and_what_to_do(self):  # #2
        text = settings.dump_error_banner(
            "config.json: invalid JSON at line 3",
            "/home/u/.config/allinoneime/config.json")
        self.assertIn("/home/u/.config/allinoneime/config.json", text)
        self.assertIn("invalid JSON at line 3", text)
        self.assertIn("damaged", text)
        self.assertIn("move it aside", text)
        self.assertIn("saving could overwrite", text)

    def test_banner_chinese(self):  # #2
        text = settings.dump_error_banner("boom", "/x/config.json", chinese=True)
        self.assertIn("配置文件可能已损坏", text)
        self.assertIn("/x/config.json", text)
        self.assertIn("重试", text)

    def window_with_banner(self):
        window = bare_window()
        window.data["about"]["configPath"] = "/x/allinoneime/config.json"
        window.error_banner = Label()
        window.error_banner_row = Widget()
        window.error_banner_row._children = [window.error_banner]
        window.notebook = Widget()
        window.notebook.sensitive = True
        return window

    def test_failed_dump_shows_banner_and_greys_pages(self):  # #2
        window = self.window_with_banner()
        window.run_async = lambda args, done=None, **_kw: done(
            False, "", "config.json is damaged")
        window.refresh()
        self.assertIn("/x/allinoneime/config.json",
                      window.error_banner.get_text())
        self.assertIn("config.json is damaged", window.error_banner.get_text())
        self.assertTrue(window.error_banner_row.shown)
        self.assertFalse(window.notebook.sensitive)

    def test_good_dump_hides_banner_and_ungreys(self):  # #2
        window = self.window_with_banner()
        window.show_dump_error("damaged")
        for page in settings.PAGES:
            setattr(window, "fill_" + page, lambda: None)
        window.apply_language = lambda: None
        window.run_async = lambda args, done=None, **_kw: done(True, "{}", "")
        window.refresh()
        self.assertFalse(window.error_banner_row.shown)
        self.assertTrue(window.notebook.sensitive)


class UnavailableSchemeTest(unittest.TestCase):
    SCHEMES = [{"id": "full", "nameZh": "全拼", "nameEn": "Full pinyin"},
               {"id": "wubi86", "nameZh": "五笔86", "nameEn": "Wubi 86"},
               {"id": "bopomofo", "nameZh": "注音", "nameEn": "Zhuyin"}]

    def test_rows_marked_unavailable(self):  # #6
        window = bare_window()
        window.data["uiLanguage"] = "en"
        combo = ComboBoxText()
        window.fill_choice_combo(combo, self.SCHEMES, "full",
                                 unavailable=settings.UNAVAILABLE_SCHEMES)
        rows = dict(combo.rows)
        self.assertEqual(rows["full"], "Full pinyin")
        self.assertIn("unavailable", rows["wubi86"])
        self.assertIn("unavailable", rows["bopomofo"])
        self.assertEqual(combo.get_active_id(), "full")

    def test_picking_unavailable_reverts_to_saved(self):  # #6
        window = bare_window()
        window.data["pinyinScheme"] = "full"
        window.scheme_combo = ComboBoxText()
        for entry in self.SCHEMES:
            window.scheme_combo.append(entry["id"], entry["nameEn"])
        window.scheme_combo.set_active_id("wubi86")
        window.characters_combo = ComboBoxText()
        window.on_scheme_changed(None)
        self.assertEqual(window.scheme_combo.get_active_id(), "full")
        self.assertTrue(window.messages and window.messages[-1][1])
        self.assertIn("Wubi 86", window.messages[-1][0])

    def general_window(self, saved_scheme, picked_scheme):
        window = bare_window()
        window.data["pinyinScheme"] = saved_scheme
        window.language_checks = {"zh": Check(True)}
        window.output_checks = {"en": Check(True)}
        window.output_first_combo = ComboBoxText()
        window.output_first_combo.append("en", "en")
        window.output_first_combo.set_active_id("en")
        for attr, ident in [("trigger_combo", "@"), ("default_combo", "zh"),
                            ("scheme_combo", picked_scheme),
                            ("characters_combo", "system"),
                            ("candidate_layout_combo", "horizontal"),
                            ("action_key_combo", "enter")]:
            combo = ComboBoxText()
            combo.append(ident, ident)
            combo.set_active_id(ident)
            setattr(window, attr, combo)
        window.clip_switch = Switch(False)
        window.clip_limit = Spin(20)
        window.fuzzy_checks = {}
        window.use_selection_switch = Switch(True)
        window.saved = []
        window.save_steps = lambda steps, **kw: window.saved.append(steps)
        return window

    def test_save_refuses_newly_picked_unavailable(self):  # #6
        window = self.general_window("full", "bopomofo")
        window.on_save_general(None)
        self.assertEqual(window.saved, [])
        self.assertTrue(window.messages and window.messages[-1][1])

    def test_save_keeps_already_saved_unavailable_untouched(self):  # #6
        window = self.general_window("wubi86", "wubi86")
        window.on_save_general(None)
        self.assertEqual(len(window.saved), 1)
        self.assertNotIn("scheme", [s[0] for s in window.saved[0]])

    def test_engine_available_schemes_can_be_picked_and_saved(self):
        # The dump carries the engine's availability: once Wubi/Zhuyin
        # data is in place, Settings must not keep blocking them from a
        # hard-coded list.
        schemes = [dict(entry, available=True) for entry in self.SCHEMES]
        window = bare_window()
        window.data["uiLanguage"] = "en"
        window.data["pinyinScheme"] = "full"
        window.data["pinyinSchemes"] = schemes
        combo = ComboBoxText()
        window.fill_choice_combo(combo, schemes, "full",
                                 unavailable=window.unavailable_schemes())
        self.assertNotIn("unavailable", dict(combo.rows)["wubi86"])
        self.assertNotIn("unavailable", dict(combo.rows)["bopomofo"])

        window.scheme_combo = ComboBoxText()
        for entry in schemes:
            window.scheme_combo.append(entry["id"], entry["nameEn"])
        window.scheme_combo.set_active_id("wubi86")
        window.characters_combo = ComboBoxText()
        window.characters_combo.append("system", "system")
        window.characters_combo.set_active_id("system")
        window.on_scheme_changed(None)
        self.assertEqual(window.scheme_combo.get_active_id(), "wubi86")

        save_window = self.general_window("full", "bopomofo")
        save_window.data["pinyinSchemes"] = schemes
        save_window.on_save_general(None)
        self.assertEqual(len(save_window.saved), 1)
        self.assertIn(["scheme", "bopomofo"], save_window.saved[0])


class NotesDestinationTest(unittest.TestCase):
    def window_with_notes(self, destination, folder=""):
        window = bare_window()
        window.data["notes"]["destination"] = destination
        window.data["notes"]["folder"] = folder
        window.notes_combo = ComboBoxText()
        window.fill_notes_destination(destination)
        window.notes_folder = Entry()
        window.notes_folder.set_text(folder)
        window.saved = []
        window.save_steps = lambda steps, **kw: window.saved.append(steps)
        return window

    def test_default_shows_local_markdown_folder(self):  # #8
        window = self.window_with_notes("notes")
        self.assertEqual(window.notes_combo.rows[0],
                         ("notes", "Notes folder (local Markdown)"))
        self.assertEqual(window.notes_combo.get_active_id(), "notes")
        self.assertNotIn("unavailable",
                         " ".join(text for _i, text in window.notes_combo.rows))
        self.assertNotIn("Apple Notes",
                         " ".join(text for _i, text in window.notes_combo.rows))

    def test_normalize_default_is_notes(self):  # #8
        self.assertEqual(settings.normalize_data({})["notes"]["destination"],
                         "notes")

    def test_folder_and_unknown_destinations(self):  # #8
        window = self.window_with_notes("folder")
        self.assertEqual([r[0] for r in window.notes_combo.rows],
                         ["folder", "notion"])
        window = self.window_with_notes("icloud")
        self.assertIn("unavailable", dict(window.notes_combo.rows)["icloud"])

    def test_saving_default_writes_nothing_and_says_where(self):  # #8
        window = self.window_with_notes("notes")
        window.on_save_notes(None)
        self.assertEqual(window.saved, [])
        self.assertIn("local Notes folder", window.messages[-1][0])

    def test_folder_edit_is_not_discarded_by_the_default_destination(self):
        window = self.window_with_notes("notes", folder="/old")
        window.notes_folder.set_text("/new")
        window.on_save_notes(None)
        self.assertEqual(window.saved, [[["notes-folder", "/new"]]])

    def test_folder_edit_is_kept_with_notion_selected(self):
        window = self.window_with_notes("notion", folder="/old")
        window.notes_folder.set_text("/new")
        window.on_save_notes(None)
        self.assertEqual(window.saved, [[["notes-folder", "/new"],
                                          ["notes-destination", "notion"]]])

    def test_folder_edit_is_not_discarded_by_an_unavailable_destination(self):
        window = self.window_with_notes("icloud", folder="/old")
        window.notes_folder.set_text("/new")
        window.on_save_notes(None)
        self.assertEqual(window.saved, [[["notes-folder", "/new"]]])


class ProviderDisplayTest(unittest.TestCase):
    def window_with_provider(self, provider):
        window = bare_window()
        window.data["uiLanguage"] = "en"
        window.data["provider"] = provider
        window.provider_combo = ComboBoxText()
        window.provider_note = Label()
        window.edit_combo = ComboBoxText()
        for name in settings.OFFERED:
            window.edit_combo.append(name, name)
        window.aws_profile_combo = ComboBoxText()
        window.backend_radios = {}
        window.autocomplete_switch = Switch(False)
        window.fill_ai()
        return window

    def test_hosted_named_unavailable_with_guidance(self):  # #1 display side
        window = self.window_with_provider("hosted")
        rows = dict(window.provider_combo.rows)
        self.assertIn("AllInOneIME Cloud (hosted)", rows["hosted"])
        self.assertIn("unavailable", rows["hosted"])
        self.assertEqual(window.provider_combo.get_active_id(), "hosted")
        note = window.provider_note.get_text()
        self.assertIn("unavailable", note)
        self.assertIn("pick bedrock, anthropic, gemini or openai", note)

    def test_apple_named_unavailable(self):  # #1 display side
        window = self.window_with_provider("apple")
        self.assertIn("Apple Intelligence (apple)",
                      dict(window.provider_combo.rows)["apple"])

    def test_offered_provider_shows_plainly(self):  # #1 display side
        window = self.window_with_provider("openai")
        self.assertEqual([r[0] for r in window.provider_combo.rows],
                         settings.OFFERED)
        self.assertNotIn("unavailable", window.provider_note.get_text())


class NewCopyTranslationTest(unittest.TestCase):
    def test_new_static_copy_has_chinese(self):
        for text in ("Notes folder (local Markdown)", "Try again",
                     "A typing scheme marked unavailable hasn't its data installed yet, "
                     "so it can't be picked here; picking one would "
                     "silently fall back to full pinyin.",
                     "Chinese and English are on for a new install and fields start in "
                     "Chinese, so pinyin types at once; uncheck Chinese (or set Start "
                     "input to English) if you type English only."):
            self.assertIn(text, settings.ZH)


class SettingsCloseTest(unittest.TestCase):
    """Round 18 item 15: the settings window's close paths — the window
    manager's button (delete-event) and Ctrl+Q — destroy the window,
    whose destroy ends the process; other keys don't."""

    def window(self):
        window = bare_window()
        window.destroyed = False
        window.destroy = lambda: setattr(window, "destroyed", True)
        return window

    def test_delete_event_destroys(self):
        window = self.window()
        self.assertTrue(window.on_delete_event(window, None))
        self.assertTrue(window.destroyed)

    def test_ctrl_q_destroys_and_other_keys_do_not(self):
        gdk = settings.Gdk
        ctrl = gdk.ModifierType.CONTROL_MASK
        for keyval, state, closes in (
                (gdk.KEY_q, ctrl, True),
                (gdk.KEY_Q, ctrl | gdk.ModifierType.SHIFT_MASK, True),
                (gdk.KEY_q, 0, False),
                (gdk.KEY_w, ctrl, False)):  # Ctrl+W, no field focused: not taken
            window = self.window()
            event = types.SimpleNamespace(keyval=keyval, state=state)
            self.assertEqual(window.on_key_press(window, event), closes)
            self.assertEqual(window.destroyed, closes)

    def press_ctrl_w(self, field, shift=False):
        window = self.window()
        window._focus = field
        gdk = settings.Gdk
        state = gdk.ModifierType.CONTROL_MASK
        if shift:
            state |= gdk.ModifierType.SHIFT_MASK
        event = types.SimpleNamespace(
            keyval=gdk.KEY_W if shift else gdk.KEY_w, state=state)
        self.assertTrue(window.on_key_press(window, event))
        self.assertFalse(window.destroyed)
        # The deletion is computed from the text, never delegated to
        # the field's `delete-from-cursor`: a password entry answers
        # that by clearing the whole field, a text view not at all.
        self.assertEqual(field.emitted, [])
        return window

    @staticmethod
    def entry(text, position=None, password=False):
        field = Entry()
        field.set_text(text)
        field.set_visibility(not password)
        field.set_position(len(text) if position is None else position)
        return field

    @staticmethod
    def text_view(text, position=None):
        field = TextView()
        buffer = field.get_buffer()
        buffer.set_text(text)
        buffer.place_cursor(buffer.get_iter_at_offset(
            len(text) if position is None else position))
        return field

    @staticmethod
    def view_text(field):
        buffer = field.get_buffer()
        return buffer.get_text(*buffer.get_bounds(), True)

    @staticmethod
    def view_cursor(field):
        buffer = field.get_buffer()
        return buffer.get_iter_at_mark(buffer.get_insert()).get_offset()

    def test_ctrl_w_password_entry_deletes_only_the_last_word(self):
        # Round 20's follow-up, on the real window: the API key field
        # (visibility off) answered the field's own word delete by
        # clearing everything — "hello world" and "aaa bbb ccc" both
        # went from their dots to none. Only the last word goes, as
        # in a plain entry, leaving the space before it.
        for text, left in (("hello world", "hello "),
                           ("aaa bbb ccc", "aaa bbb ")):
            field = self.entry(text, password=True)
            self.press_ctrl_w(field)
            self.assertEqual(field.get_text(), left)
            self.assertEqual(field.get_position(), len(left))

    def test_ctrl_w_plain_entry_deletes_the_word_before_the_cursor(self):
        # The plain entry's own Ctrl+Backspace result, kept: the word
        # goes, the space or punctuation before it stays; trailing
        # spaces go with the word; mid-word, only up to the cursor.
        for text, position, left, cursor in (
                ("hello world", None, "hello ", 6),
                ("hello world ", None, "hello ", 6),
                ("sk-proj-abc123", None, "sk-proj-", 8),
                ("hello world", 8, "hello rld", 6),
                ("hello world", 6, "world", 0)):
            field = self.entry(text, position)
            self.press_ctrl_w(field)
            self.assertEqual(field.get_text(), left, text)
            self.assertEqual(field.get_position(), cursor, text)

    def test_ctrl_w_text_view_deletes_the_word_before_the_cursor(self):
        field = self.text_view("hello world")
        self.press_ctrl_w(field)
        self.assertEqual(self.view_text(field), "hello ")
        self.assertEqual(self.view_cursor(field), 6)
        field = self.text_view("line one\nline two")
        self.press_ctrl_w(field)
        self.assertEqual(self.view_text(field), "line one\nline ")
        self.assertEqual(self.view_cursor(field), 14)

    def test_ctrl_w_deletes_the_selection_instead_of_a_word(self):
        field = self.entry("hello world", password=True)
        field.select_region(2, 8)
        self.press_ctrl_w(field)
        self.assertEqual(field.get_text(), "herld")
        self.assertEqual(field.get_position(), 2)
        self.assertEqual(field.get_selection_bounds(), ())
        field = self.text_view("hello world")
        buffer = field.get_buffer()
        buffer.select_range(buffer.get_iter_at_offset(8),
                            buffer.get_iter_at_offset(2))
        self.press_ctrl_w(field)
        self.assertEqual(self.view_text(field), "herld")
        self.assertEqual(self.view_cursor(field), 2)
        self.assertEqual(buffer.get_selection_bounds(), ())

    def test_ctrl_w_at_the_start_deletes_nothing(self):
        # No word before the cursor: the key is still the field's
        # (taken, window stays open), the text stands.
        field = self.entry("hello world", position=0, password=True)
        self.press_ctrl_w(field)
        self.assertEqual(field.get_text(), "hello world")
        self.assertEqual(field.get_position(), 0)
        field = self.text_view("hello world", position=0)
        self.press_ctrl_w(field)
        self.assertEqual(self.view_text(field), "hello world")
        self.assertEqual(self.view_cursor(field), 0)

    def test_ctrl_w_chinese_deletes_one_character(self):
        # No spaces to bound a Chinese word by, and no segmentation
        # to guess one with: a character at a time, rather than the
        # whole run the field's own word delete takes.
        for text, left in (("你好世界", "你好世"),
                           ("hello 世界", "hello 世"),
                           ("世界hello", "世界")):
            field = self.entry(text)
            self.press_ctrl_w(field)
            self.assertEqual(field.get_text(), left, text)
            self.assertEqual(field.get_position(), len(left), text)

    def test_ctrl_w_shift_still_deletes_and_plain_w_types(self):
        # GtkEntry binds no Ctrl+W of its own (round 20: the API key
        # field's dots stood unchanged), so the window answers it;
        # Shift/Caps Lock with it still deletes, plain w is typing,
        # and a field that can't be edited keeps its text.
        field = self.entry("hello world")
        self.press_ctrl_w(field, shift=True)
        self.assertEqual(field.get_text(), "hello ")
        window = self.window()
        window._focus = field
        event = types.SimpleNamespace(keyval=settings.Gdk.KEY_w, state=0)
        self.assertFalse(window.on_key_press(window, event))
        self.assertEqual(field.get_text(), "hello ")
        field = self.entry("hello world")
        field.set_editable(False)
        self.press_ctrl_w(field)
        self.assertEqual(field.get_text(), "hello world")

    def test_ctrl_alt_w_and_q_are_not_the_windows_keys(self):
        # Ctrl+Alt+W is not Ctrl+W (a desktop or app shortcut of its
        # own): it must not delete a word, and Ctrl+Alt+Q must not
        # quit the window either. Plain Ctrl+W/Q still answer.
        field = self.entry("hello world")
        window = self.window()
        window._focus = field
        alt_ctrl = (settings.Gdk.ModifierType.CONTROL_MASK
                    | settings.Gdk.ModifierType.MOD1_MASK)
        for keyval in (settings.Gdk.KEY_w, settings.Gdk.KEY_q):
            event = types.SimpleNamespace(keyval=keyval, state=alt_ctrl)
            self.assertFalse(window.on_key_press(window, event))
        self.assertEqual(field.get_text(), "hello world")
        self.assertFalse(settings.is_delete_word_key(
            settings.Gdk.KEY_w, alt_ctrl))
        self.assertFalse(settings.is_quit_key(settings.Gdk.KEY_q, alt_ctrl))
        self.assertTrue(settings.is_delete_word_key(
            settings.Gdk.KEY_w, settings.Gdk.ModifierType.CONTROL_MASK))
        self.assertTrue(settings.is_quit_key(
            settings.Gdk.KEY_q, settings.Gdk.ModifierType.CONTROL_MASK))


class FirstRunKeyringProbeTest(unittest.TestCase):
    """Round 18 item 14: a just-created, still-locked keyring (the no-PAM
    first run) is retried and named as locked with an unlock-and-recheck
    fix, told apart from no keyring at all."""

    def firstrun(self):
        # The saved interface language pinned to English, as
        # FirstRunLanguageTest pins it, so the words asserted are English
        # whatever this machine's own config says.
        old = {k: os.environ.get(k) for k in ("AIOIME_CONFIG", "LANG",
                                              "LC_ALL", "LC_MESSAGES")}
        with tempfile.TemporaryDirectory() as tmp:
            tool = pathlib.Path(tmp) / "allinoneime-config"
            tool.write_text("#!/bin/sh\necho 'interface language: en'\n")
            tool.chmod(0o755)
            os.environ["AIOIME_CONFIG"] = str(tool)
            os.environ["LANG"] = "en_US.UTF-8"
            os.environ.pop("LC_ALL", None)
            os.environ.pop("LC_MESSAGES", None)
            try:
                return load_module("allinoneime_firstrun_probe",
                                   "allinoneime-firstrun")
            finally:
                for key, value in old.items():
                    if value is None:
                        os.environ.pop(key, None)
                    else:
                        os.environ[key] = value

    @staticmethod
    def scripted(*stores):
        """A `secret-tool` stand-in: each store answers the next scripted
        (returncode, stderr); lookup reads the probe back; clear works."""
        calls = []

        def run(argv, **_kw):
            calls.append(argv[1])
            if argv[1] == "store":
                code, err = stores[min(calls.count("store") - 1,
                                       len(stores) - 1)]
                return types.SimpleNamespace(returncode=code, stdout="",
                                             stderr=err)
            if argv[1] == "lookup":
                return types.SimpleNamespace(returncode=0, stdout="probe\n",
                                             stderr="")
            return types.SimpleNamespace(returncode=0, stdout="", stderr="")
        return run, calls

    def test_locked_then_unlocked_answers_ok_after_retry(self):
        module = self.firstrun()
        run, calls = self.scripted(
            (1, "secret-tool: Cannot create an item in a locked collection"),
            (0, ""))
        waits, retries = [], []
        status, _detail = module.keyring_probe(
            run=run, sleep=waits.append,
            on_retry=lambda s, a: retries.append((s, a)))
        self.assertEqual(status, module.KEYRING_OK)
        self.assertEqual(calls.count("store"), 2)
        self.assertEqual(retries, [(module.KEYRING_LOCKED, 1)])
        self.assertEqual(len(waits), 1)

    def test_still_locked_is_named_locked_with_the_fix(self):
        module = self.firstrun()
        run, calls = self.scripted(
            (1, "secret-tool: Cannot create an item in a locked collection"))
        status, _detail = module.keyring_probe(run=run, sleep=lambda _s: None)
        self.assertEqual(status, module.KEYRING_LOCKED)
        self.assertEqual(calls.count("store"), 3)
        text = module.keyring_message(status)
        self.assertIn("not unlocked yet", text)
        self.assertIn("Check again", text)
        self.assertNotIn("install gnome-keyring", text)

    def test_no_service_is_unavailable_not_locked(self):
        module = self.firstrun()
        run, _calls = self.scripted(
            (1, "secret-tool: The name org.freedesktop.secrets was not "
                "provided by any .service files"))
        status, _detail = module.keyring_probe(run=run, sleep=lambda _s: None)
        self.assertEqual(status, module.KEYRING_UNAVAILABLE)
        self.assertIn("install gnome-keyring",
                      module.keyring_message(status))

    def test_dismissed_prompt_is_not_reprompted(self):
        module = self.firstrun()
        run, calls = self.scripted(
            (1, "secret-tool: The prompt was dismissed"))
        status, _detail = module.keyring_probe(run=run, sleep=lambda _s: None)
        self.assertEqual(status, module.KEYRING_LOCKED)
        self.assertEqual(calls.count("store"), 1)

    def test_unanswered_prompt_is_not_reprompted(self):
        # A prompt left unanswered until the call times out: asking
        # again pops it back up, three times over, and the waits and
        # the cleanup calls stretch the step to about a minute. One
        # unanswered prompt is the locked answer; Check again is the
        # way back, as with a dismissed one.
        import subprocess as subprocess_module
        module = self.firstrun()
        calls = []

        def run(argv, **kw):
            calls.append((argv[1], kw.get("timeout")))
            if argv[1] == "store":
                raise subprocess_module.TimeoutExpired(argv, kw.get("timeout"))
            return types.SimpleNamespace(returncode=0, stdout="", stderr="")
        status, _detail = module.keyring_probe(run=run, sleep=lambda _s: None)
        self.assertEqual(status, module.KEYRING_LOCKED)
        self.assertEqual([c for c, _t in calls].count("store"), 1)
        # The cleanup clear is best-effort and must not hold the step
        # for another full prompt timeout.
        clear_timeouts = [t for c, t in calls if c == "clear"]
        self.assertTrue(clear_timeouts and max(clear_timeouts) <= 3)

    def test_missing_secret_tool_is_not_retried(self):
        module = self.firstrun()
        calls = []

        def run(argv, **_kw):
            calls.append(argv[1])
            raise FileNotFoundError("secret-tool")
        status, _detail = module.keyring_probe(run=run, sleep=lambda _s: None)
        self.assertEqual(status, module.KEYRING_UNAVAILABLE)
        self.assertEqual(calls.count("store"), 1)


class CommandNameTest(unittest.TestCase):
    """Round 18, item 13: a digit command name was first refused at
    Save, and typing the name in a Chinese field garbled it. The
    editor now refuses non-letters as typed and says so live."""

    def test_name_problem(self):
        problem = settings.CommandEditor.name_problem
        self.assertIsNone(problem(""))
        self.assertIsNone(problem("hello"))
        self.assertIsNone(problem("Hello"))
        self.assertIsNotNone(problem("hello8"))
        self.assertIsNotNone(problem("123"))
        self.assertIsNotNone(problem("你好"))
        self.assertIsNotNone(problem("a" * 25))

    def test_editor_ctrl_w_deletes_the_word(self):
        # The editor is modal: the settings window's Ctrl+W handler
        # never sees keys typed in it, so the dialog answers Ctrl+W
        # in its own text fields the same way.
        editor = settings.CommandEditor.__new__(settings.CommandEditor)
        field = Entry()
        field.set_text("hello world")
        editor.get_focus = lambda: field
        event = types.SimpleNamespace(
            keyval=settings.Gdk.KEY_w,
            state=settings.Gdk.ModifierType.CONTROL_MASK)
        self.assertTrue(editor.on_key_press(editor, event))
        self.assertEqual(field.get_text(), "hello ")
        event = types.SimpleNamespace(
            keyval=settings.Gdk.KEY_w,
            state=(settings.Gdk.ModifierType.CONTROL_MASK
                   | settings.Gdk.ModifierType.MOD1_MASK))
        self.assertFalse(editor.on_key_press(editor, event))
        self.assertEqual(field.get_text(), "hello ")

    def test_saved_invalid_name_is_flagged_on_open(self):
        # The live name check ran only on typing: a saved name with
        # digits opened with no error shown and Save enabled, and
        # was first refused at Save. The editor now runs the check
        # as it opens (the stub can't build the whole dialog, so
        # the wiring is asserted in the source, as #9's is).
        source = (HERE / "allinoneime-settings").read_text()
        self.assertIn("self.on_name_changed(self.name_entry)", source)

    def test_insert_refuses_digits_and_chinese(self):
        editor = settings.CommandEditor.__new__(settings.CommandEditor)
        stopped = []

        class FakeEntry:
            def stop_emission_by_name(self, name):
                stopped.append(name)

        editor.on_name_insert(FakeEntry(), "8", 1, 0)
        editor.on_name_insert(FakeEntry(), "你", 1, 0)
        editor.on_name_insert(FakeEntry(), "a", 1, 0)
        self.assertEqual(stopped, ["insert-text", "insert-text"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
