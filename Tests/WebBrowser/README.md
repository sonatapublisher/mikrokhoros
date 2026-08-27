# mikrokhoros Web browser harness

This directory is a development/CI-only Playwright harness. It is deliberately
outside the Swift package targets and is never included in the `khoros` runtime.

The mock host serves `Sources/MikroKhorosWeb/Resources/index.html`,
`app.js`, `styles.css`, and their referenced assets directly from the checked-in
repository. It only supplies the API boundary and does not copy or transform
the Web client. Each test starts a fresh loopback host and opens its base URL
directly. The harness deliberately sends no bootstrap request, token fragment,
or cookie; reloads, deep links, tabs, and browser profiles exercise the same
plain loopback endpoint.

Install the pinned development dependency and run the suite from this
directory:

```sh
npm ci
npm test
```

The default suite runs every test against both named projects, `chromium` and
`webkit`. For a quick local smoke run, target Chromium explicitly:

```sh
npm test -- --project=chromium
```

CI should provision both browser runtimes before running the suite:

```sh
npx playwright install --with-deps chromium webkit
```

To list the tests without launching a browser:

```sh
npm run test:list
```

The repository-level command should be:

```sh
(cd Tests/WebBrowser && npm ci && npm test)
```

The package lock pins the Node dependency while the CI image owns browser
provisioning. A platform image without WebKit may still list the WebKit
project, but must not silently claim that its WebKit run passed.
