(function (root) {
  "use strict";

  const radians = Math.PI / 180;
  const phi = angle => Math.sin(angle * radians);
  const albersN = (phi(25) + phi(47)) / 2;
  const albersC = Math.cos(25 * radians) ** 2 + 2 * albersN * phi(25);
  const albersRho = angle => Math.sqrt(albersC - 2 * albersN * phi(angle)) / albersN;
  const albersRho0 = albersRho(0);
  const caches = new Map();

  function project(longitude, latitude, scope) {
    if (scope === "china") {
      const theta = albersN * (longitude - 105) * radians;
      const rho = albersRho(latitude);
      return [100 * rho * Math.sin(theta), 100 * (rho * Math.cos(theta) - albersRho0)];
    }
    const latitudeSquared = (latitude * radians) ** 2;
    const latitudeFourth = latitudeSquared ** 2;
    return [
      longitude * (0.8707 - 0.131979 * latitudeSquared + latitudeFourth *
        (-0.013791 + latitudeFourth * (0.003971 * latitudeSquared - 0.001529 * latitudeFourth))),
      -latitude * (1.007226 + latitudeSquared *
        (0.015085 + latitudeFourth * (-0.044475 + 0.028874 * latitudeSquared - 0.005916 * latitudeFourth))),
    ];
  }

  function compile(scope) {
    if (caches.has(scope)) return caches.get(scope);
    const rows = root.GaoFootprintAtlas?.[scope];
    if (!rows?.length || !root.Path2D) return null;

    const bounds = [Infinity, Infinity, -Infinity, -Infinity];
    const regions = rows.map(region => {
      const path = new Path2D();
      for (const ring of region.rings) {
        let previousLongitude;
        for (const [lon, lat] of ring) {
          const [x, y] = project(lon, lat, scope);
          if (previousLongitude === undefined || Math.abs(lon - previousLongitude) > 180) path.moveTo(x, y);
          else path.lineTo(x, y);
          previousLongitude = lon;
          bounds[0] = Math.min(bounds[0], x);
          bounds[1] = Math.min(bounds[1], y);
          bounds[2] = Math.max(bounds[2], x);
          bounds[3] = Math.max(bounds[3], y);
        }
        path.closePath();
      }
      return { id: scope === "china" ? region.id : region.countryID, path };
    });
    const map = { bounds, regions };
    caches.set(scope, map);
    return map;
  }

  function pinLocations(visits, scope, scale, dx, dy, width, height) {
    const points = [];
    for (const visit of visits) {
      if (!Number.isFinite(visit.longitude) || !Number.isFinite(visit.latitude) ||
          Math.abs(visit.longitude) > 180 || Math.abs(visit.latitude) > 90) continue;
      const [x, y] = project(visit.longitude, visit.latitude, scope);
      const left = x * scale + dx;
      const top = y * scale + dy;
      if (left >= 0 && left <= width && top >= 0 && top <= height) {
        points.push({ x: left, y: top, visit });
      }
    }
    return points;
  }

  function drawJourney(context, journey, progress, locate) {
    const from = journey.origin, to = journey.destination;
    if (![from?.longitude, from?.latitude, to?.longitude, to?.latitude].every(Number.isFinite)) return;
    const difference = (to.longitude - from.longitude + 540) % 360 - 180;
    const at = fraction => {
      const longitude = from.longitude + fraction * difference;
      return { longitude: (longitude + 540) % 360 - 180, latitude: from.latitude + (to.latitude - from.latitude) * fraction };
    };
    context.beginPath();
    let previous;
    for (let segment = 0; segment <= 40; segment++) {
      const next = at(segment / 40);
      const [x, y] = locate(next);
      if (!previous || Math.abs(previous.longitude - next.longitude) > 180) context.moveTo(x, y);
      else context.lineTo(x, y);
      previous = next;
    }
    context.lineWidth = 2;
    context.strokeStyle = "#477467";
    context.stroke();
    const [x, y] = locate(at(progress));
    context.beginPath();
    context.arc(x, y, 5.5, 0, 2 * Math.PI);
    context.fillStyle = "#25483e";
    context.fill();
    context.lineWidth = 1.5;
    context.strokeStyle = "#fffdf7";
    context.stroke();
  }

  function draw(canvas, visits, options = {}) {
    if (!canvas) return [];
    const width = canvas.clientWidth;
    const height = canvas.clientHeight;
    const context = canvas.getContext("2d");
    const scope = options.scope === "china" ? "china" : "world";
    const map = compile(scope);
    if (!width || !height || !context || !map) return [];

    const ratio = Math.min(root.devicePixelRatio || 1, 3);
    const pixelWidth = Math.round(width * ratio);
    const pixelHeight = Math.round(height * ratio);
    if (canvas.width !== pixelWidth) canvas.width = pixelWidth;
    if (canvas.height !== pixelHeight) canvas.height = pixelHeight;
    const [x0, y0, x1, y1] = map.bounds;
    const scale = Math.min(Math.max(1, width - 22) / (x1 - x0), Math.max(1, height - 18) / (y1 - y0));
    const dx = width / 2 - (x1 + x0) * scale / 2;
    const dy = height / 2 - (y1 + y0) * scale / 2;
    const visited = new Set(visits.map(visit => scope === "china" ?
      visit.legacy?.provinceId ?? visit.provinceID : visit.legacy?.countryId ?? visit.countryID));

    context.setTransform(ratio, 0, 0, ratio, 0, 0);
    context.fillStyle = "#f3efe5";
    context.fillRect(0, 0, width, height);
    context.save();
    context.transform(scale, 0, 0, scale, dx, dy);
    context.strokeStyle = "#c9bdab";
    context.lineWidth = 0.65 / scale;
    for (const region of map.regions) {
      context.fillStyle = visited.has(region.id) ? "#e6cca0" : "#fbf9f2";
      context.fill(region.path, "evenodd");
      context.stroke(region.path);
    }
    context.restore();

    const points = pinLocations(visits, scope, scale, dx, dy, width, height);
    for (const point of points) {
      const selected = point.visit.id === options.selectedId;
      context.beginPath();
      context.arc(point.x, point.y, selected ? 5.5 : 3.8, 0, 2 * Math.PI);
      context.fillStyle = selected ? "#4e672c" : "#9b5b1c";
      context.fill();
      context.strokeStyle = "#fffdf7";
      context.lineWidth = 1.2;
      context.stroke();
    }
    if (options.journey) drawJourney(context, options.journey, options.progress, place => {
      const [x, y] = project(place.longitude, place.latitude, scope);
      return [x * scale + dx, y * scale + dy];
    });
    return points;
  }

  root.GaoFootprintMap = { draw };
})(globalThis);
