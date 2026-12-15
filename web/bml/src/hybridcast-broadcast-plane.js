(() => {
    const attribute = "data-kiririn-broadcast-plane";
    const backgrounds = new CSSStyleSheet();
    const hitTesting = new CSSStyleSheet();
    hitTesting.replaceSync("* { pointer-events: auto !important }");
    const elements = new Map();
    let serial = 0;
    let broadcast;

    const overlap = (first, second) => {
        const left = Math.max(first.left, second.left), right = Math.min(first.right, second.right);
        const top = Math.max(first.top, second.top), bottom = Math.min(first.bottom, second.bottom);
        return left < right && top < bottom ? {left, top, right, bottom} : null;
    };

    function isBehindVideo(element, video, rect) {
        const {left, top, right, bottom} = rect;
        for (const [x, y] of [[0.5, 0.5], [0.1, 0.1], [0.9, 0.1], [0.1, 0.9], [0.9, 0.9]]) {
            const hits = document.elementsFromPoint(left + (right - left) * x, top + (bottom - top) * y);
            const videoIndex = hits.indexOf(video);
            if (videoIndex >= 0 && hits.indexOf(element) > videoIndex) return true;
        }
        return false;
    }

    // A computed URL can contain commas, whitespace, and escaped quotes.
    function layers(value) {
        const result = [];
        let start = 0, depth = 0, quoted = false;
        for (let index = 0; index < value.length; index++) {
            const character = value[index];
            if (character === "\\") index++;
            else if (character === '"') quoted = !quoted;
            else if (!quoted && character === "(") depth++;
            else if (!quoted && character === ")") depth--;
            else if (!quoted && !depth && character === ",") {
                result.push(value.slice(start, index).trim());
                start = index + 1;
            }
        }
        result.push(value.slice(start).trim());
        return result;
    }

    const repeated = (values, index) => values[index % values.length];
    const transparent = "rgba(0, 0, 0, 0)";
    const paintsBackground = style => style.backgroundImage !== "none" || style.backgroundColor !== transparent;

    function hasAnimatedBackground(element, style) {
        const durations = layers(style.transitionDuration);
        const transitions = layers(style.transitionProperty).some((property, index) =>
            (property === "all" || property.startsWith("background") || property.startsWith("--")) &&
            parseFloat(repeated(durations, index)) > 0);
        return transitions || element.getAnimations().some(animation =>
            animation.effect?.getKeyframes().some(frame => Object.keys(frame).some(property =>
                property.startsWith("background") || property.startsWith("--"))));
    }

    function readLayers(style) {
        const images = layers(style.backgroundImage);
        const properties = [
            "background-size", "background-position-x", "background-position-y", "background-repeat",
            "background-origin", "background-clip", "background-attachment", "background-blend-mode",
        ].map(property => layers(style.getPropertyValue(property)));
        return images.map((value, index) => {
            const match = /^url\("(.*)"\)$/s.exec(value);
            const url = match?.[1].replace(/\\(?:([\da-f]{1,6})\s?|(.)|$)/gi,
                (_, code, escaped) => code ? String.fromCodePoint(parseInt(code, 16)) : escaped ?? "");
            const [size, x, y, repeat, origin, clip, attachment, blend] =
                properties.map(values => repeated(values, index));
            return {url, value, size, x, y, repeat, origin, clip, attachment, blend};
        });
    }

    function length(value, total) {
        if (/^-?(?:\d*\.)?\d+px$/.test(value)) return parseFloat(value);
        if (/^-?(?:\d*\.)?\d+%$/.test(value)) return total * parseFloat(value) / 100;
        if (value === "0") return 0;
        const calc = /^calc\((-?[\d.]+)% ([+-]) ([\d.]+)px\)$/.exec(value);
        if (calc) return total * Number(calc[1]) / 100 + (calc[2] === "-" ? -1 : 1) * Number(calc[3]);
        return NaN;
    }

    function position(value, total) {
        if (value === "center") return total / 2;
        const [side, offset] = value?.split(/\s+/, 2) ?? [];
        if (side === "right" || side === "bottom") return total - (offset ? length(offset, total) : 0);
        if (side === "left" || side === "top") return offset ? length(offset, total) : 0;
        return length(value, total);
    }

    function imageSize(value, box, image) {
        const naturalWidth = image.naturalWidth, naturalHeight = image.naturalHeight;
        if (value === "contain" || value === "cover") {
            const scale = Math[value === "contain" ? "min" : "max"](
                box.width / naturalWidth, box.height / naturalHeight);
            return [naturalWidth * scale, naturalHeight * scale];
        }
        const [horizontal, vertical = "auto"] = value.split(/\s+(?![^()]*\))/);
        const width = horizontal === "auto" ? null : length(horizontal, box.width);
        const height = vertical === "auto" ? null : length(vertical, box.height);
        return [width ?? (height === null ? naturalWidth : height * naturalWidth / naturalHeight),
            height ?? (width === null ? naturalHeight : width * naturalHeight / naturalWidth)];
    }

    function boxAt(box, inset) {
        const [top, right, bottom, left] = inset;
        return {x: box.x + left, y: box.y + top,
            width: Math.max(0, box.width - left - right), height: Math.max(0, box.height - top - bottom)};
    }

    function axisAligned(element, cache) {
        if (!element) return true;
        if (cache.has(element)) return cache.get(element);
        const {transform, scale, rotate, perspective} = getComputedStyle(element);
        const matrix = transform === "none" ? null : new DOMMatrixReadOnly(transform);
        const aligned = (!matrix || (matrix.is2D && matrix.a > 0 && matrix.d > 0 && !matrix.b && !matrix.c)) &&
            (scale === "none" || scale.split(/\s+/).every(value => Number(value) > 0)) &&
            (rotate === "none" || rotate === "0deg") && perspective === "none" &&
            axisAligned(element.parentElement, cache);
        cache.set(element, aligned);
        return aligned;
    }

    function dimensions(element, style, rect, canvasBackground) {
        const sides = ["Top", "Right", "Bottom", "Left"];
        const border = sides.map(side => parseFloat(style["border" + side + "Width"]) || 0);
        const padding = sides.map(side => parseFloat(style["padding" + side]) || 0);
        const extraWidth = style.boxSizing === "border-box" ? 0 : border[1] + border[3] + padding[1] + padding[3];
        const extraHeight = style.boxSizing === "border-box" ? 0 : border[0] + border[2] + padding[0] + padding[2];
        const width = style.width.endsWith("px") ? parseFloat(style.width) + extraWidth : element.offsetWidth;
        const height = style.height.endsWith("px") ? parseFloat(style.height) + extraHeight : element.offsetHeight;
        const zoom = element.currentCSSZoom || 1;
        const scaleX = width ? rect.width / width : zoom;
        const scaleY = height ? rect.height / height : zoom;
        const box = {x: 0, y: 0, width, height};
        const paddingBox = boxAt(box, border);
        const boxes = {"border-box": box, "padding-box": paddingBox, "content-box": boxAt(paddingBox, padding)};
        const area = canvasBackground ? {
            x: 0, y: 0,
            width: Math.max(width, (innerWidth - rect.left) / scaleX, element.scrollWidth),
            height: Math.max(height, (innerHeight - rect.top) / scaleY, element.scrollHeight),
        } : box;
        return {boxes, area, scaleX, scaleY};
    }

    function tile(ctx, image, layer, clip, origin) {
        const [width, height] = imageSize(layer.size, origin, image);
        const x = origin.x + position(layer.x, origin.width - width);
        const y = origin.y + position(layer.y, origin.height - height);
        if (![x, y, width, height].every(Number.isFinite) || width < 0 || height < 0) return false;
        if (!width || !height) return true;
        const repeat = {
            repeat: [true, true], "no-repeat": [false, false], "repeat-x": [true, false],
            "repeat-y": [false, true], "repeat no-repeat": [true, false], "no-repeat repeat": [false, true],
        }[layer.repeat];
        if (!repeat) return false;
        const [repeatX, repeatY] = repeat;
        const firstX = repeatX ? x + Math.floor((clip.x - x) / width) * width : x;
        const firstY = repeatY ? y + Math.floor((clip.y - y) / height) * height : y;
        const endX = repeatX ? clip.x + clip.width : x + width;
        const endY = repeatY ? clip.y + clip.height : y + height;
        const columns = repeatX ? Math.ceil((endX - firstX) / width) : 1;
        const rows = repeatY ? Math.ceil((endY - firstY) / height) : 1;
        if (!Number.isFinite(columns * rows) || columns * rows > 16384) return false;
        ctx.save();
        ctx.beginPath();
        ctx.rect(clip.x, clip.y, clip.width, clip.height);
        ctx.clip();
        for (let row = 0; row < rows; row++) {
            for (let column = 0; column < columns; column++) {
                ctx.drawImage(image, firstX + column * width, firstY + row * height, width, height);
            }
        }
        ctx.restore();
        return true;
    }

    function readyImage(element, state, url) {
        const image = new Image();
        // Reuse the page's normal image policy and cache. The canvas is never read back.
        image.onload = image.onerror = () => {
            if (elements.get(element) === state) update(broadcast);
        };
        image.src = url;
        return image;
    }

    function setCanvasSize(name, width, height) {
        return document.getCSSCanvasContext("2d", name, width, height);
    }

    function paint(element, state, geometry, cutout, rootBackground) {
        const {area, boxes} = geometry;
        const {color, layers: paintLayers, images, name} = state;
        if ((rootBackground || element.localName !== "img") && color === transparent && !images.size) return null;
        if ([...images.values()].some(image => !image.complete || !image.naturalWidth || !image.naturalHeight)) {
            return null;
        }
        const clip = rootBackground ? "border-box" : paintLayers.at(-1).clip;
        const fingerprint = JSON.stringify([geometry, cutout, clip]);
        if (state.paint === fingerprint) return state.declaration;
        const width = Math.ceil(area.width), height = Math.ceil(area.height);
        if (width <= 0 || height <= 0 || width * height > 16777216) return null;
        const ctx = setCanvasSize(name, width, height);
        if (!ctx) return null;
        state.allocated = true;
        ctx.setTransform(width / area.width, 0, 0, height / area.height, 0, 0);
        ctx.clearRect(0, 0, area.width, area.height);
        const colorBox = rootBackground ? area : boxes[clip];
        ctx.fillStyle = color;
        ctx.fillRect(colorBox.x, colorBox.y, colorBox.width, colorBox.height);
        for (const layer of paintLayers.toReversed()) {
            if (layer.url && !tile(ctx, images.get(layer.url), layer,
                rootBackground ? area : boxes[layer.clip], boxes[layer.origin])) return null;
        }
        ctx.clearRect(cutout.x, cutout.y, cutout.width, cutout.height);
        state.paint = fingerprint;
        const commonClip = paintLayers.every(layer => layer.clip === clip) ? clip : "border-box";
        state.applied = {clip: commonClip, width: area.width, height: area.height};
        state.declaration = `
            background-color: transparent !important;
            background-image: -webkit-canvas(${name}) !important;
            background-repeat: no-repeat !important;
            background-position: 0 0 !important;
            background-size: ${area.width}px ${area.height}px !important;
            background-origin: border-box !important;
            background-clip: ${commonClip} !important;
            background-attachment: scroll !important;
        `;
        return state.declaration;
    }

    function release(element, state) {
        if (element.getAttribute(attribute) === state.name) element.removeAttribute(attribute);
        if (state.allocated) setCanvasSize(state.name, 1, 1);
        elements.delete(element);
    }

    function update(video) {
        broadcast = video;
        if (typeof document.getCSSCanvasContext !== "function") return;
        const root = document.documentElement;
        const rect = video?.isConnected && video.getBoundingClientRect();
        const viewport = {left: 0, top: 0, right: innerWidth, bottom: innerHeight};
        const videoArea = rect && overlap(rect, viewport);
        const rules = [];
        const active = new Set();
        const selectors = new Map();
        const alignment = new Map();
        backgrounds.disabled = true;
        try {
            if (videoArea && getComputedStyle(video).visibility === "visible" && axisAligned(video, alignment)) {
                document.adoptedStyleSheets = [...document.adoptedStyleSheets, hitTesting];
                const body = document.body;
                const propagated = body && root.localName === "html" &&
                    !paintsBackground(getComputedStyle(root)) && paintsBackground(getComputedStyle(body));
                for (const element of document.querySelectorAll("*")) {
                    if ((element !== video && video.contains(element)) || (propagated && element === body)) continue;
                    const rootBackground = element === root;
                    const box = element.getBoundingClientRect();
                    const intersection = rootBackground ? videoArea : overlap(box, videoArea);
                    if (!intersection) continue;
                    const source = propagated && rootBackground ? body : element;
                    const style = getComputedStyle(source);
                    if (style.visibility !== "visible" || style.display === "none") continue;
                    if (hasAnimatedBackground(source, style)) continue;
                    const image = element instanceof HTMLImageElement && style.clipPath === "none" &&
                        style.maskImage === "none" && style.webkitBoxReflect === "none" &&
                        style.boxShadow === "none" && style.outlineStyle === "none" && style.filter === "none";
                    if (!image && !paintsBackground(style)) continue;
                    if (!rootBackground && !element.contains(video) && !isBehindVideo(element, video, intersection)) continue;
                    if (element.getClientRects().length !== 1 || !axisAligned(element, alignment)) continue;

                    const boxStyle = source === element ? style : getComputedStyle(element);
                    const geometry = dimensions(element, boxStyle, box, rootBackground);
                    const cutout = {
                        x: (intersection.left - box.left) / geometry.scaleX,
                        y: (intersection.top - box.top) / geometry.scaleY,
                        width: (intersection.right - intersection.left) / geometry.scaleX,
                        height: (intersection.bottom - intersection.top) / geometry.scaleY,
                    };
                    if (!Object.values(cutout).every(Number.isFinite)) continue;
                    const paintLayers = readLayers(style);
                    const supported = paintLayers.length && paintLayers.every(layer =>
                        (layer.value === "none" || layer.url) && layer.attachment === "scroll" &&
                        layer.blend === "normal" && layer.origin in geometry.boxes && layer.clip in geometry.boxes);
                    const sameClip = paintLayers.every(layer => layer.clip === paintLayers[0].clip);
                    const corners = ["TopLeft", "TopRight", "BottomLeft", "BottomRight"];
                    const hasRadius = corners.some(corner => boxStyle["border" + corner + "Radius"] !== "0px");
                    if (!image && (!supported || (!sameClip && hasRadius))) continue;

                    const original = JSON.stringify([style.backgroundColor, paintLayers, image]);
                    let state = elements.get(element);
                    if (!state || state.original !== original) {
                        const name = state?.name ?? "kiririn-hc-" + ++serial;
                        state = {original, name, color: style.backgroundColor, layers: paintLayers,
                            images: new Map(), allocated: state?.allocated};
                        elements.set(element, state);
                        if (!image) {
                            for (const {url} of paintLayers) {
                                if (url && !state.images.has(url)) state.images.set(url, readyImage(element, state, url));
                            }
                        }
                    }
                    active.add(element);
                    const selector = `[${attribute}="${state.name}"]`;
                    let declaration;
                    if (image) {
                        const {width, height} = geometry.area;
                        const {x, y, width: cutWidth, height: cutHeight} = cutout;
                        const right = x + cutWidth, bottom = y + cutHeight;
                        declaration = `clip-path: polygon(evenodd, 0 0, ${width}px 0, ${width}px ${height}px, 0 ${height}px, 0 0,
                            ${x}px ${y}px, ${right}px ${y}px, ${right}px ${bottom}px, ${x}px ${bottom}px, ${x}px ${y}px) !important;`;
                    } else {
                        declaration = paint(element, state, geometry, cutout, rootBackground);
                    }
                    if (!declaration) continue;
                    if (element.getAttribute(attribute) !== state.name) element.setAttribute(attribute, state.name);
                    const clearBody = propagated && rootBackground;
                    selectors.set(element, {state, image, clearBody});
                    rules.push(`${selector} { ${declaration} }`);
                    if (clearBody) rules.push(`${selector} > body { background-color: transparent !important; background-image: none !important; }`);
                }
            }
        } finally {
            document.adoptedStyleSheets = document.adoptedStyleSheets.filter(sheet => sheet !== hitTesting);
            if (!document.adoptedStyleSheets.includes(backgrounds)) {
                document.adoptedStyleSheets = [...document.adoptedStyleSheets, backgrounds];
            }
            backgrounds.replaceSync(rules.join("\n"));
            backgrounds.disabled = false;
        }
        // Inline !important declarations can veto the replacement. Restore the whole background in that case.
        for (const [element, {state, image, clearBody}] of selectors) {
            const style = getComputedStyle(element);
            const replaced = image ? style.clipPath.startsWith("polygon(") : appliedBackground(style, state);
            if (!replaced || (clearBody && paintsBackground(getComputedStyle(document.body)))) {
                element.removeAttribute(attribute);
            }
        }
        for (const [element, state] of elements) {
            if (!active.has(element)) release(element, state);
        }
    }

    function appliedBackground(style, {name, applied}) {
        const [width, height] = style.backgroundSize.split(/\s+/);
        return style.backgroundImage === `-webkit-canvas(${name})` && style.backgroundColor === transparent &&
            style.backgroundClip === applied.clip && style.backgroundOrigin === "border-box" &&
            style.backgroundAttachment === "scroll" && style.backgroundRepeat === "no-repeat" &&
            parseFloat(style.backgroundPositionX) === 0 && parseFloat(style.backgroundPositionY) === 0 &&
            Math.abs(length(width, 0) - applied.width) < 0.01 && Math.abs(length(height, 0) - applied.height) < 0.01;
    }

    Object.defineProperty(window, "__kiririnHybridcastBroadcastPlane", {value: Object.freeze({update})});
})();
