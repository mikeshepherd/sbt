{
  description = "sbt built from this checkout";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

  outputs =
    { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; };
      inherit (pkgs) lib;
      jdk = pkgs.jdk21;
      version = "2.1.0-SNAPSHOT";
      sbtnVersion = "2.1.0-e5346417";
      sbtnDist = pkgs.linkFarm "sbtn-dist" (
        lib.mapAttrsToList (name: hash: {
          name = "v${sbtnVersion}/${name}";
          path = pkgs.fetchurl {
            url = "https://github.com/sbt/sbtn-dist/releases/download/v${sbtnVersion}/${name}";
            inherit hash;
          };
        }) {
          "sbtn-aarch64-pc-linux-${sbtnVersion}.tar.gz" = "sha256-KINPHbPq8X0+9i3CQbRzsa6ixU+tDobykMhMwPq8UWQ=";
          "sbtn-universal-apple-darwin-${sbtnVersion}.tar.gz" = "sha256-TK1D99idAB1quRe/Az8fdK9/m255BtlctTTpU2m1HKY=";
          "sbtn-x86_64-pc-linux-${sbtnVersion}.tar.gz" = "sha256-PBqp/VM51Qy6wJVgZhkBGInzBc9KKPNg1IDul1KKlNA=";
          "sbtn-x86_64-pc-win32-${sbtnVersion}.zip" = "sha256-+LDBKeiczMt9jE/vTUmE6LVotWOnbtgO0+EwsvTngE8=";
        }
      );
      buildDefinition = lib.cleanSourceWith {
        src = self;
        filter =
          path: type:
          let
            relative = lib.removePrefix "${self}/" (toString path);
          in
          relative == "build.sbt"
          || (type == "directory" && !lib.hasInfix "/" relative)
          || relative == "project"
          || relative == "launcher-package"
          || (
            (lib.hasPrefix "project/" relative || lib.hasPrefix "launcher-package/" relative)
            && (
              type == "directory"
              || lib.hasSuffix ".scala" relative
              || lib.hasSuffix ".sbt" relative
              || lib.hasSuffix ".properties" relative
            )
          );
      };
      sbtDependencies = pkgs.stdenvNoCC.mkDerivation {
        pname = "sbt-dependencies";
        inherit version;
        src = buildDefinition;
        nativeBuildInputs = [ pkgs.sbt pkgs.coursier jdk pkgs.cacert ];
        outputHashMode = "recursive";
        outputHashAlgo = "sha256";
        outputHash = "sha256-rK2jLTje98XoiZWssqviyLtPx0Un8Ecfn33m2TC4YaA=";

        buildPhase = ''
          runHook preBuild
          export HOME="$TMPDIR/home"
          mkdir -p "$HOME" "$out"
          export JAVA_HOME=${jdk}
          export CI=true
          export COURSIER_CACHE="$out/coursier"
          cs fetch ch.epfl.scala:scalafix-cli_3.9.0:0.14.9 >/dev/null
          cs fetch ch.epfl.scala:scalafix-cli_2.12.21:0.14.9 >/dev/null
          cs fetch net.hamnaberg:dataclass-scalafix_2.13:0.3.0 >/dev/null
          sbt --server -batch -Dsbt.io.virtual=false -Dsbt.server.autostart=false \
            -Dsbt.boot.directory="$out/sbt-boot" \
            -Dsbt.ivy.home="$out/ivy2" \
            "sbtRoot / update" \
            "lmCoursierShaded / update" \
            "dist / update" \
            "launcherPackage / update" \
            "launcherPackageIntegrationTest / update" \
            "community-build / update" \
            "exampleWorkProj / update" \
            "hashBenchmark / update"
          runHook postBuild
        '';
        installPhase = "true";
      };
      sbt = pkgs.stdenvNoCC.mkDerivation {
        pname = "sbt";
        inherit version;
        src = self;
        nativeBuildInputs = [ pkgs.sbt pkgs.unzip pkgs.makeWrapper jdk pkgs.cacert ];
        buildInputs = [ sbtDependencies ];
        dontPatchShebangs = true;
        dontPatchELF = true;

        buildPhase = ''
          runHook preBuild
          export HOME="$TMPDIR/home"
          mkdir -p "$HOME"
          cp -r ${sbtDependencies}/sbt-boot "$HOME/sbt-boot"
          cp -r ${sbtDependencies}/coursier "$HOME/coursier"
          if [ -d ${sbtDependencies}/ivy2 ]; then
            cp -r ${sbtDependencies}/ivy2 "$HOME/ivy2"
          else
            mkdir -p "$HOME/ivy2"
          fi
          chmod -R u+w "$HOME"
          export JAVA_HOME=${jdk}
          export CI=true
          export COURSIER_CACHE="$HOME/coursier"
          sbt --server -batch -Dsbt.io.virtual=false -Dsbt.server.autostart=false \
            -Dsbt.boot.directory="$HOME/sbt-boot" \
            -Dsbt.ivy.home="$HOME/ivy2" \
            "sbtRoot / publishLocalBinAll" \
            "bundledLauncherProj / Compile / packageBin"
          launcher=$(find target/out -type f -name sbt-launch.jar -print -quit)
          test -n "$launcher"
          mkdir -p target/out/jvm/u/sbt-launcher-packaging \
            target/out/jvm/scala-2.12.21/dist/lib/local-preloaded
          cp "$launcher" target/out/jvm/u/sbt-launcher-packaging/sbt-launch.jar
          cp -r "$HOME/ivy2/local/." target/out/jvm/scala-2.12.21/dist/lib/local-preloaded/
          sbt --server -batch -Dsbt.io.virtual=false -Dsbt.server.autostart=false \
            -Dsbt.boot.directory="$HOME/sbt-boot" \
            -Dsbt.ivy.home="$HOME/ivy2" \
            -Dsbt.build.version=${version} -Dsbt.build.offline=true \
            'project launcherPackage' \
            'set sbtnJarsBaseUrl := "file://${sbtnDist}"' \
            'Universal / packageBin'
          runHook postBuild
        '';

        installPhase = ''
          runHook preInstall
          package=$(find target/out/jvm/u/sbt-launcher-packaging/universal -maxdepth 1 -name '*.zip' -print -quit)
          test -n "$package"
          unzip -q "$package" -d "$TMPDIR/distribution"
          mkdir -p "$out/bin" "$out/share/sbt"
          cp -a "$TMPDIR/distribution/sbt/." "$out/share/sbt/"
          for bin in "$out/share/sbt/bin/"*; do
            if [ "''${bin##*/}" != sbt ]; then
              ln -s "$bin" "$out/bin/''${bin##*/}"
            fi
          done
          ln -s "$out/share/sbt/conf" "$out/conf"
          ln -s "$out/share/sbt/LICENSE" "$out/LICENSE"
          ln -s "$out/share/sbt/NOTICE" "$out/NOTICE"
          cat > "$out/share/sbt-bootstrap-repositories" <<EOF
          [repositories]
            bundled-sbt: file://$out/share/sbt/lib/local-preloaded/, [organization]/[module]/[revision]/[type]s/[artifact](-[classifier]).[ext], bootOnly
            local
            maven-central: https://repo1.maven.org/maven2/
          EOF
          makeWrapper ${pkgs.bash}/bin/bash "$out/bin/sbt" \
            --add-flags "$out/share/sbt/bin/sbt -Dsbt.repository.config=$out/share/sbt-bootstrap-repositories"
          runHook postInstall
        '';

        doInstallCheck = true;
        installCheckPhase = ''
          runHook preInstallCheck
          export HOME="$TMPDIR/install-home"
          mkdir -p "$HOME"
          grep -Fq 'declare init_sbt_version=${version}' "$out/share/sbt/bin/sbt"
          grep -Fxq '  local' "$out/share/sbt-bootstrap-repositories"
          test -x "$out/bin/sbtn-x86_64-pc-linux"
          test -f "$out/bin/sbt-launch.jar"
          test -f "$out/share/sbt/lib/local-preloaded/org.scala-sbt/sbt/${version}/jars/sbt.jar"
          cmp "$out/share/sbt/lib/local-preloaded/org.scala-sbt/sbt/${version}/jars/sbt.jar" \
            "$TMPDIR/home/ivy2/local/org.scala-sbt/sbt/${version}/jars/sbt.jar"
          test -f "$out/share/sbt/lib/local-preloaded/org.scala-sbt/main_3/${version}/jars/main_3.jar"
          cmp "$out/share/sbt/lib/local-preloaded/org.scala-sbt/main_3/${version}/jars/main_3.jar" \
            "$TMPDIR/home/ivy2/local/org.scala-sbt/main_3/${version}/jars/main_3.jar"
          unzip -Z1 "$out/share/sbt/lib/local-preloaded/org.scala-sbt/main_3/${version}/jars/main_3.jar" \
            | grep -Fx 'sbt/internal/server/BuildServerProtocol$.class'
          cp -r ${sbtDependencies}/coursier "$HOME/coursier"
          chmod -R u+w "$HOME/coursier"
          export COURSIER_CACHE="$HOME/coursier"
          mkdir -p "$HOME/project" "$HOME/.sbt" \
            "$HOME/.ivy2/local/local.test/cache-fixture/1.0/ivys" \
            "$HOME/.ivy2/local/local.test/cache-fixture/1.0/jars" "$TMPDIR/empty-jar"
          printf '[repositories]\n  local\n  maven-central: https://repo1.maven.org/maven2/\n' > "$HOME/.sbt/repositories"
          cat > "$HOME/.ivy2/local/local.test/cache-fixture/1.0/ivys/ivy.xml" <<'EOF'
          <ivy-module version="2.0">
            <info organisation="local.test" module="cache-fixture" revision="1.0"/>
            <publications><artifact name="cache-fixture" type="jar" ext="jar"/></publications>
          </ivy-module>
          EOF
          jar cf "$HOME/.ivy2/local/local.test/cache-fixture/1.0/jars/cache-fixture.jar" -C "$TMPDIR/empty-jar" .
          printf 'sbt.version=${version}\n' > "$HOME/project/build.properties"
          printf 'scalaVersion := "3.9.0"\n' > "$HOME/build.sbt"
          cd "$HOME"
          set -o pipefail
          "$out/bin/sbt" --server --no-colors -batch -Dsbt.server.autostart=false \
            -Duser.home="$HOME" "show sbtVersion" \
            'set libraryDependencies += "local.test" % "cache-fixture" % "1.0"' update \
            2>&1 | tee "$TMPDIR/sbt-version.log"
          grep -Fxq "[info] ${version}" "$TMPDIR/sbt-version.log"
          runHook postInstallCheck
        '';

        meta = {
          description = "sbt built from source with a JVM launcher";
          homepage = "https://www.scala-sbt.org/";
          license = lib.licenses.asl20;
          mainProgram = "sbt";
          platforms = [ system ];
        };
      };
      sbtn = pkgs.runCommand "sbtn-${sbtnVersion}" {
        meta = {
          description = "Native sbt client from the upstream distribution";
          homepage = "https://www.scala-sbt.org/";
          license = lib.licenses.asl20;
          mainProgram = "sbtn";
          platforms = [ system ];
        };
      } ''
        mkdir -p "$out/bin"
        ln -s ${sbt}/bin/sbtn-x86_64-pc-linux "$out/bin/sbtn"
      '';
    in
    {
      packages.${system} = {
        inherit sbt sbtn;
        default = sbt;
      };
      devShells.${system}.default = pkgs.mkShellNoCC {
        packages = [ jdk pkgs.sbt ];
      };
    };
}
