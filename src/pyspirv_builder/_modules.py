"""The PySpirv modules a shader may import, read into memory for the compiler.

The compiler runs as wasm without a file system, so what the shader imports
is found here and handed over as sources by dotted name, from the same places
``pyspirvc`` looks:

1. the folder of the shader;
2. the ``site-packages`` given, or else the one of the nearest ``.venv``
   above the shader (or of ``VIRTUAL_ENV``);
3. the environment this runs in (for a build, the shader libraries listed in
   ``[build-system] requires``).

From a site-packages folder only the packages a distribution declares under
the ``pyspirv.modules`` entry point are taken, editable installs (``.pth``)
included. ``pyspirv`` itself is the compiler's builtin, never read.

Only what the imports lead to is read, whatever else lies beside the shader.
Which of it the shader uses is the compiler's to say: a few modules more than
it asks for do no harm.
"""

from __future__ import annotations

import ast
import importlib.metadata
import os
import textwrap
from collections.abc import Mapping
from functools import cached_property
from pathlib import Path

BUILTIN = "pyspirv"
#: A package's own source goes to the compiler as ``package.__init__``.
INIT = "__init__"


class ModuleFinder:
    """What one shader imports: ``sources`` by dotted name, for the compiler,
    and ``files``, where each was read, by the name the compiler's errors use."""

    def __init__(self, text: str, source: Path | None, site_packages: Path | None = None,
                 given: Mapping[str, str] | None = None):
        self.sources: dict[str, str] = dict(given or {})
        self.files: dict[str, Path] = {}
        self._given = dict(self.sources)
        self._folder = source.parent if source is not None else None
        self._site_packages = site_packages
        self._listings: dict[Path, dict[str, bool]] = {}
        #: Every name looked up, and whether there is a module of that name.
        self._known: dict[str, bool] = {}
        self._packages: set[str] = set()
        #: Names a source reads from something: maybe a module of a package.
        self._mentioned: set[str] = set()
        self._scan(text, "", is_package=False)
        looked_up = -1
        while looked_up != len(self._known):
            looked_up = len(self._known)
            for package in sorted(self._packages):
                for name in sorted(self._mentioned):
                    self._find(f"{package}.{name}")

    def _scan(self, text: str, module: str, is_package: bool) -> None:
        """Finds what the imports in ``text`` name."""
        try:
            tree = ast.parse(textwrap.dedent(text))
        except (SyntaxError, ValueError, RecursionError):
            return   # the compiler's to report, if it reads it
        for node in ast.walk(tree):
            if isinstance(node, ast.Attribute):
                self._mentioned.add(node.attr)
            elif isinstance(node, ast.Import):
                for alias in node.names:
                    if alias.name != BUILTIN:
                        self._find(alias.name)
            elif isinstance(node, ast.ImportFrom):
                base = _absolute(node, module, is_package)
                if base and base != BUILTIN:
                    self._find(base)
                    self._mentioned.update(a.name for a in node.names if a.name != "*")

    def _find(self, name: str) -> bool:
        """Whether ``name`` is a module, which is then among the sources, with
        what it imports itself."""
        if name in self._known:
            return self._known[name]
        parent = name.rpartition(".")[0]
        if parent and not (self._find(parent) and parent in self._packages):
            self._known[name] = False
            return False
        if name == BUILTIN:
            self._known[name] = True
            self._packages.add(name)
            return True
        found = self._locate(name)
        self._known[name] = found is not None
        if found is None:
            return False
        text, is_package = found
        if is_package:
            self._packages.add(name)
        if text is not None:
            self._scan(text, name, is_package)
        return True

    def _locate(self, name: str) -> tuple[str | None, bool] | None:
        """The source of ``name`` and whether it is a package; no source for a
        folder without an ``__init__.py``."""
        is_package = any(key.startswith(name + ".") for key in self._given)
        text = self._given.get(name, self._given.get(f"{name}.{INIT}"))
        if text is not None or is_package:
            return text, is_package
        parts = name.split(".")
        for folder, declared in self._roots():
            if declared is not None and not _allows(declared, name):
                continue
            above = folder.joinpath(*parts[:-1])
            listing = self._listing(above)
            if listing.get(parts[-1] + ".py") is False:
                file = above / (parts[-1] + ".py")
                text = _read(file)
                if text is not None:
                    self.sources[name] = text
                    self.files["/".join(parts) + ".py"] = file
                    return text, False
            if listing.get(parts[-1]):
                file = above / parts[-1] / f"{INIT}.py"
                text = _read(file)
                if text is not None:
                    self.sources[f"{name}.{INIT}"] = text
                    self.files["/".join(parts) + f"/{INIT}.py"] = file
                return text, True
        return None

    def _roots(self):
        """The folders to look in and what may be imported from each: anything
        (None), or what is declared there. The environments are only looked
        through for a module that is not beside the shader."""
        if self._folder is not None:
            yield self._folder, None
        yield from self._environments

    @cached_property
    def _environments(self) -> list[tuple[Path, set[str]]]:
        sites: list[Path] = []
        if self._site_packages is not None:
            sites.append(self._site_packages)
        else:
            venv = _nearest_venv(self._folder) if self._folder is not None else None
            if venv is None and os.environ.get("VIRTUAL_ENV"):
                venv = Path(os.environ["VIRTUAL_ENV"])
            if venv is not None:
                sites += _site_packages(venv)
        found = [path for site in sites for path in _search_paths(site)]
        return found + _running_environment()

    def _listing(self, folder: Path) -> dict[str, bool]:
        """What is in ``folder``, and whether each is a folder itself."""
        if folder not in self._listings:
            try:
                with os.scandir(folder) as entries:
                    self._listings[folder] = {entry.name: entry.is_dir() for entry in entries}
            except OSError:
                self._listings[folder] = {}
        return self._listings[folder]


def _absolute(node: ast.ImportFrom, module: str, is_package: bool) -> str | None:
    """The module ``from <module> import …`` names, seen from ``module``."""
    if not node.level:
        return node.module
    package = module.split(".") if module else []
    if not is_package:
        package = package[:-1]
    if node.level > len(package):
        return None
    package = package[:len(package) - node.level + 1]
    return ".".join([*package, *(node.module.split(".") if node.module else [])])


def _allows(declared: set[str], name: str) -> bool:
    """``name`` is a declared module, inside one, or a package on the way to one."""
    return any(name == d or name.startswith(d + ".") or d.startswith(name + ".") for d in declared)


def _read(file: Path) -> str | None:
    try:
        return file.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError):
        return None


def _nearest_venv(folder: Path) -> Path | None:
    folder = folder.resolve()
    for candidate in (folder, *folder.parents):
        venv = candidate / ".venv"
        if venv.is_dir():
            return venv
    return None


def _site_packages(venv: Path) -> list[Path]:
    found = sorted(p for p in (venv / "lib").glob("python*/site-packages") if p.is_dir())
    windows = venv / "Lib" / "site-packages"
    if not found and windows.is_dir():
        found.append(windows)
    return found


def _search_paths(site: Path) -> list[tuple[Path, set[str]]]:
    """The folder and the ones its ``.pth`` files add, with the modules declared there."""
    declared: set[str] = set()
    folders = [site]
    try:
        entries = sorted(site.iterdir())
    except OSError:
        return []
    for entry in entries:
        if entry.name.endswith(".dist-info"):
            declared |= declared_modules(_read(entry / "entry_points.txt") or "")
        elif entry.suffix == ".pth":
            for line in (_read(entry) or "").splitlines():
                path = line.strip()
                if not path or path.startswith("#") or path.startswith(("import ", "import\t")):
                    continue
                folder = Path(path) if Path(path).is_absolute() else site / path
                if folder.is_dir():
                    folders.append(folder)
    return [(folder, declared) for folder in folders]


def declared_modules(entry_points: str) -> set[str]:
    """The modules an ``entry_points.txt``'s ``[pyspirv.modules]`` section names."""
    modules: set[str] = set()
    in_section = False
    for raw in entry_points.splitlines():
        line = raw.strip()
        if line.startswith("["):
            in_section = line == "[pyspirv.modules]"
            continue
        if in_section and "=" in line:
            module = line.split("=", 1)[1].strip().split(":")[0].strip()
            if module:
                modules.add(module)
    return modules


def _running_environment() -> list[tuple[Path, set[str]]]:
    """The PySpirv modules installed where this runs."""
    found: list[tuple[Path, set[str]]] = []
    for dist in importlib.metadata.distributions():
        declared = {ep.value.split(":")[0].strip() for ep in dist.entry_points if ep.group == "pyspirv.modules"}
        if not declared:
            continue
        root = Path(str(dist.locate_file("")))
        found.append((root, declared))
        # An editable install keeps its source elsewhere, behind a .pth file.
        for file in dist.files or []:
            if file.suffix == ".pth":
                for line in (_read(Path(str(dist.locate_file(file)))) or "").splitlines():
                    path = line.strip()
                    if path and not path.startswith(("#", "import ")) and Path(path).is_dir():
                        found.append((Path(path), declared))
    return found
