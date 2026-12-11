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


class Label(Widget):
    pass


class Frame(Widget):
    pass


class Window(Widget):
    def get_title(self):
        return self._text

    def set_title(self, text):
        self._text = text


class Dialog(Widget):
    pass


class Entry(Widget):
    def get_placeholder_text(self):
        return getattr(self, "_placeholder", "")

    def set_placeholder_text(self, text):
        self._placeholder = text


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
        ComboBoxText=ComboBoxText, Notebook=Notebook)
    glib = types.SimpleNamespace(timeout_add=lambda *_a: 1,
                                 idle_add=lambda fn: fn())
    repository.Gtk = gtk
    repository.GLib = glib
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


if __name__ == "__main__":
    unittest.main(verbosity=2)
