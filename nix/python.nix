# One interpreter for Houdini and dash: both need what nixpkgs lacks or ships
# wrong, starting with SQLAlchemy 1.3 for gino.
{python3}: let
  python = python3.override {
    self = python;
    packageOverrides = pyself: _: {
      # gino needs < 1.4, and nixpkgs' sqlalchemy_1_3 actually ships 1.4 code.
      # Replacing sqlalchemy itself keeps a 2.x from shadowing it on the path.
      sqlalchemy = pyself.buildPythonPackage rec {
        pname = "SQLAlchemy";
        version = "1.3.24";
        format = "setuptools";
        src = pyself.fetchPypi {
          inherit pname version;
          hash = "sha256-67t3fL+TEjWbiXv4G6ANrg9ctp+6KhgmXcwYpvXvdRk=";
        };
        env.DISABLE_SQLALCHEMY_CEXT = "1";
        doCheck = false;
        pythonImportsCheck = ["sqlalchemy"];
      };

      # gino is pinned to SQLAlchemy < 1.4 and is not in nixpkgs.
      gino = pyself.buildPythonPackage rec {
        pname = "gino";
        version = "1.0.1";
        format = "setuptools";
        src = pyself.fetchPypi {
          inherit pname version;
          hash = "sha256-/kGJ6C/p0gxKXwP8d1+5HBaAYcUXa0yVYjyu7yIxYVA=";
        };
        propagatedBuildInputs = [pyself.asyncpg pyself.sqlalchemy];
        doCheck = false;
        pythonImportsCheck = ["gino"];
      };

      cacheout = pyself.buildPythonPackage rec {
        pname = "cacheout";
        version = "0.17.0";
        pyproject = true;
        src = pyself.fetchPypi {
          inherit pname version;
          hash = "sha256-OObq1YKOcY6EUQKf6bbAxvnKNRzzIcc/jga2DkryetE=";
        };
        build-system = [pyself.setuptools];
        doCheck = false;
        pythonImportsCheck = ["cacheout"];
      };

      # dash only below.
      sanic-session = pyself.buildPythonPackage rec {
        pname = "sanic_session";
        version = "0.8.0";
        format = "setuptools";
        src = pyself.fetchPypi {
          inherit pname version;
          hash = "sha256-ycUA8BXyJXfVycd0PWN3QbUPl+Fon6eVMY1hS227WNg=";
        };
        # Unmaintained since Sanic 21; Sanic 23 changed the cookie API under it.
        patches = [./patches/sanic-session-add-cookie.patch];
        propagatedBuildInputs = [pyself.sanic pyself.ujson];
        doCheck = false;
        pythonImportsCheck = ["sanic_session"];
      };

      fast-autocomplete = pyself.buildPythonPackage rec {
        pname = "fast-autocomplete";
        version = "0.9.0";
        format = "setuptools";
        src = pyself.fetchPypi {
          inherit pname version;
          hash = "sha256-9wDLon4zj7HOdKB74aI3CAAAQ5ZnjBndhnW90CLO1NI=";
        };
        # It reads its own version through pkg_resources, gone from setuptools.
        postPatch = ''
          substituteInPlace fast_autocomplete/__init__.py \
            --replace-fail "import pkg_resources" "" \
            --replace-fail 'pkg_resources.get_distribution("fast-autocomplete").version' '"${version}"'
        '';
        propagatedBuildInputs = [pyself.levenshtein];
        doCheck = false;
        pythonImportsCheck = ["fast_autocomplete"];
      };

      # 0.9.9 is what dash pins; newer releases pull in OpenCV. Its Pillow < 9
      # bound is only a packaging pin, lsb.hide works on current Pillow.
      stegano = pyself.buildPythonPackage rec {
        pname = "stegano";
        version = "0.9.9";
        # The sdist builds with full poetry; the wheel is pure Python.
        format = "wheel";
        src = pyself.fetchPypi {
          inherit pname version;
          format = "wheel";
          dist = "py3";
          python = "py3";
          hash = "sha256-PWEg5U0h1W5YAwem/LyUyIbvy0EeYsVa3QX0lpRTms8=";
        };
        pythonRelaxDeps = true;
        propagatedBuildInputs = with pyself; [pillow piexif crayons];
        pythonImportsCheck = ["stegano.lsb"];
      };
    };
  };
in
  python
