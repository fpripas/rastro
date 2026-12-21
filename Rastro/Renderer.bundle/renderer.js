// Rastro's diagram and math renderer. It runs in a hidden web view that can't fetch anything
// (see the page's Content-Security-Policy). Document text arrives only as call arguments, never
// as code. Each call draws one item into #stage and reports where it is, so the app can capture it.
"use strict";

(function () {
  const stage = document.getElementById("stage");
  let mermaidTheme = null;
  let diagramCount = 0;
  let fontsLoaded = null;

  // KaTeX's fonts load only when text first uses them, which would be after the drawing is
  // captured. Load them all, from the bundle, before the first formula.
  function loadFonts() {
    if (!fontsLoaded) {
      const loads = [];
      document.fonts.forEach(function (face) { loads.push(face.load().catch(function () { return null; })); });
      fontsLoaded = Promise.all(loads);
    }
    return fontsLoaded;
  }

  function clear(dark) {
    stage.replaceChildren();
    document.documentElement.className = dark ? "dark" : "light";
  }

  function measure(item) {
    // A zero-size inline box at the end marks the baseline, so inline math lines up with text.
    const marker = document.createElement("span");
    marker.className = "baseline";
    item.appendChild(marker);
    const box = item.getBoundingClientRect();
    const mark = marker.getBoundingClientRect();
    return { x: box.left, y: box.top, width: box.width, height: box.height, baseline: mark.bottom - box.top };
  }

  function renderMath(source, display, item) {
    katex.render(source, item, {
      displayMode: display,
      throwOnError: true,
      trust: false,
      strict: "ignore",
      maxSize: 40,
      maxExpand: 1000,
      output: "html",
    });
  }

  async function renderDiagram(source, dark, item) {
    const theme = dark ? "dark" : "default";
    if (mermaidTheme !== theme) {
      mermaid.initialize({
        startOnLoad: false,
        securityLevel: "strict",
        theme: theme,
        suppressErrorRendering: true,
        maxTextSize: 50000,
        maxEdges: 1000,
        fontFamily: "-apple-system, BlinkMacSystemFont, 'Helvetica Neue', sans-serif",
      });
      mermaidTheme = theme;
    }
    diagramCount += 1;
    const result = await mermaid.render("rastro-diagram-" + diagramCount, source);
    // Mermaid's strict mode sanitizes the SVG; the page's policy also blocks scripts and requests.
    item.innerHTML = result.svg;
    const svg = item.querySelector("svg");
    const box = svg && svg.viewBox && svg.viewBox.baseVal;
    if (box && box.width > 0 && box.height > 0) {
      // Draw at the diagram's own size; the app scales it down to fit the column.
      svg.setAttribute("width", box.width);
      svg.setAttribute("height", box.height);
      svg.style.maxWidth = "none";
    }
  }

  window.rastroRender = async function (kind, source, display, dark) {
    clear(dark);
    const item = document.createElement(display ? "div" : "span");
    item.className = "item";
    stage.appendChild(item);
    try {
      if (kind === "math") {
        await loadFonts();
        renderMath(source, display, item);
      } else {
        await renderDiagram(source, dark, item);
      }
      item.getBoundingClientRect(); // lay out now, so any font it needs starts loading
      await document.fonts.ready;
      return measure(item);
    } catch (error) {
      clear(dark);
      return { error: String((error && error.message) || error) };
    }
  };
})();
