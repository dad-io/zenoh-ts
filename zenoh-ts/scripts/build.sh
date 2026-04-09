#!/usr/bin/env bash

ORIGINAL_DIR="$(pwd)"
SCRIPTDIR="$(cd "$(dirname "$0")" >/dev/null 2>&1 && pwd)"
cd "$SCRIPTDIR/.."

# Print usage info
print_usage() {
    echo "Usage: yarn build [component] [subcomponent]"
    echo "Options:"
    echo "  --help     - Show this help message"
    echo ""
    echo "Components (default: library):"
    echo "  library    - Build only library (WASM module and TypeScript)"
    echo "  tests      - Build only tests"
    echo "  examples   - Build only examples"
    echo "    Subcomponents for examples:"
    echo "    deno     - Build only Deno examples"
    echo "    browser  - Build only browser examples"
    echo "  ALL        - Build everything"
    echo ""
    echo "If no component is specified, builds the library by default."
}

# Install common dependencies
install_deps() {
    # install dependencies if needed
    if [ ! -d "./node_modules" ]; then
        yarn install || exit 1
    fi
}

# Build the library (WASM module and TypeScript)
build_library() {
    echo "Building library..."
    # build wasm module
    cd ../zenoh-keyexpr-wasm
    cargo install wasm-pack --locked || exit 1
    wasm-pack build --target bundler --out-dir ../zenoh-ts/src/key_expr || exit 1
    cd "$SCRIPTDIR/.."

    # compile typescript and copy wasm module
    npx tsc || exit 1
    cp ./src/key_expr/*wasm* ./dist/key_expr/
    echo "Library build completed."

    build_library_web
}

# Build the browser-native library variant (dist-web/).
#
# Issues addressed:
#   1. wasm-bindgen --target bundler emits `import * as wasm from "./*.wasm"`,
#      which browsers reject (application/wasm is not a valid JS MIME type).
#   2. The same codegen uses `module.require('util')` as a TextDecoder fallback,
#      which throws ReferenceError in browsers.
#   3. The TypeScript output uses bare npm specifiers (channel-ts, typed-duration,
#      @thi.ng/leb128, ...) which browsers can't resolve without an importmap.
#
# Fixes:
#   - Re-run wasm-pack with --target web (browser-native codegen: fetch +
#     WebAssembly.instantiate, globalThis.TextDecoder, no module.require).
#   - Append top-level `await __wbg_init()` so the wrapper auto-initializes,
#     keeping the TS source unchanged.
#   - Bundle the resulting dist/ with esbuild (--bundle --format=esm
#     --platform=browser) to inline all bare-specifier deps into a single
#     dist-web/index.js.
#
# Must be called AFTER build_library (reuses ./dist/ as the bundle input).
build_library_web() {
    echo "Building browser-native library (dist-web)..."

    rm -rf ./dist-web ./dist-web.tmp
    mkdir -p ./dist-web

    # 1. Stage: copy the already-built dist/, then replace its key_expr/ with
    #    --target web codegen.
    cp -R ./dist ./dist-web.tmp
    rm -rf ./dist-web.tmp/key_expr
    # --out-name matches the filenames the TS source imports (./key_expr/zenoh_keyexpr_wrapper.js).
    cd ../zenoh-keyexpr-wasm
    wasm-pack build --target web \
        --out-name zenoh_keyexpr_wrapper \
        --out-dir ../zenoh-ts/dist-web.tmp/key_expr || exit 1
    cd "$SCRIPTDIR/.."

    # 2. Auto-initialize via top-level await so the wrapper module exposes
    #    populated exports immediately to importers (no init() call needed
    #    from consumer code). Top-level await is ES2022 — supported in all
    #    modern browsers.
    cat >> ./dist-web.tmp/key_expr/zenoh_keyexpr_wrapper.js <<'EOF'

// Auto-initialize for browser-native (no-bundler) usage.
await __wbg_init();
EOF

    # 3. Bundle into a single file. The --target web wasm wrapper uses
    #    `new URL("./zenoh_keyexpr_wrapper_bg.wasm", import.meta.url)` which
    #    esbuild leaves as a runtime expression; after bundling, import.meta.url
    #    is the bundle URL, so we copy the .wasm next to the bundle (step 4).
    npx esbuild ./dist-web.tmp/index.js \
        --bundle \
        --format=esm \
        --platform=browser \
        --target=es2022 \
        --outfile=./dist-web/index.js || exit 1

    # 4. Place the .wasm next to the bundle so the runtime URL resolves.
    cp ./dist-web.tmp/key_expr/zenoh_keyexpr_wrapper_bg.wasm ./dist-web/

    # 5. Cleanup staging dir.
    rm -rf ./dist-web.tmp

    echo "Browser-native library build completed (./dist-web/index.js)."
}

# Build tests
build_tests() {
    echo "Building tests..."
    cd tests
    # yarn install works too but test coverage works only with deno install
    deno install || exit 1
    yarn verify || exit 1
    cd "$SCRIPTDIR/.."
    echo "Tests build completed."
}

# Build Deno examples
build_examples_deno() {
    echo "Building Deno examples..."
    cd examples/deno
    deno install || exit 1
    yarn verify || exit 1
    cd "$SCRIPTDIR/.."
    echo "Deno examples build completed."
}

# Build browser examples
build_examples_browser() {
    echo "Building browser examples..."
    cd examples/browser/chat
    yarn install || exit 1
    yarn build || exit 1
    cd "$SCRIPTDIR/.."
    
    cd examples/browser/nuxt
    yarn install || exit 1
    yarn build || exit 1
    cd "$SCRIPTDIR/.."
    echo "Browser examples build completed."
}

# Build examples
build_examples() {
    local subcomponent="$1"
    
    if [ -z "$subcomponent" ] || [ "$subcomponent" = "ALL" ]; then
        echo "Building all examples..."
        build_examples_deno
        build_examples_browser
        echo "All examples build completed."
    elif [ "$subcomponent" = "deno" ]; then
        build_examples_deno
    elif [ "$subcomponent" = "browser" ]; then
        build_examples_browser
    else
        echo "Unknown examples subcomponent: $subcomponent"
        print_usage
        exit 1
    fi
}

# Process command line arguments
component="$1"

# Check for help flag
if [ "$component" = "--help" ] || [ "$component" = "-h" ]; then
    print_usage
    exit 0
fi

# If no parameters passed, build library by default
if [ -z "$component" ]; then
    component="library"
fi

subcomponent="$2"

case "${component}" in
    "library")
        install_deps
        build_library
        ;;
    "tests")
        install_deps
        build_library
        build_tests
        ;;
    "examples")
        install_deps
        build_library
        build_examples "$subcomponent"
        ;;
    "ALL")
        install_deps
        build_library
        build_tests
        build_examples
        ;;
    *)
        print_usage
        exit 1
        ;;
esac

cd "$ORIGINAL_DIR"