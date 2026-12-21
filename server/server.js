#!/usr/bin/env node
/*
 * RoyMMusic reference music API.
 *
 * Starts two HTTP mirrors (primary + backup) that serve the same catalog so you
 * can exercise multi-line routing, health checks and automatic failover.
 *
 *   node server/server.js
 *
 * Optional environment variables:
 *   PORT=8787              primary port
 *   BACKUP_PORT=8788       backup port (set to 0 to disable the backup mirror)
 *   HOST=0.0.0.0           bind address
 *   PRIMARY_DELAY_MS=25    artificial latency for the primary mirror
 *   BACKUP_DELAY_MS=180    artificial latency for the backup mirror
 *   PRIMARY_DOWN=1         make the primary mirror answer HTTP 503 (failover test)
 */

"use strict";

const fs = require("fs");
const http = require("http");
const path = require("path");
const { URL } = require("url");

const ROOT = path.resolve(__dirname, "..");
const RESOURCES = path.join(ROOT, "RoyMMusic", "Resources");
const AUDIO_DIR = path.join(RESOURCES, "Demo", "audio");
const LYRICS_DIR = path.join(RESOURCES, "Demo", "lyrics");
const ASSETS_DIR = path.join(RESOURCES, "Assets.xcassets");

const HOST = process.env.HOST || "0.0.0.0";
const PRIMARY_PORT = Number(process.env.PORT || 8787);
const BACKUP_PORT = process.env.BACKUP_PORT === undefined ? 8788 : Number(process.env.BACKUP_PORT);
const PRIMARY_DELAY_MS = Number(process.env.PRIMARY_DELAY_MS || 25);
const BACKUP_DELAY_MS = Number(process.env.BACKUP_DELAY_MS || 180);
const PRIMARY_DOWN = process.env.PRIMARY_DOWN === "1";

const CATALOG = [
  {
    id: "neon_rain",
    title: "霓虹雨夜",
    artist: "RoyM实验室",
    album: "午夜频率",
    duration: 46.29,
    coverAsset: "CoverNeonRain"
  },
  {
    id: "ocean_4am",
    title: "凌晨四点的海",
    artist: "林间电波",
    album: "潮汐来信",
    duration: 54.33,
    coverAsset: "CoverOcean4AM"
  },
  {
    id: "cloud_walk",
    title: "云端散步",
    artist: "NOVA",
    album: "漂浮日记",
    duration: 42.16,
    coverAsset: "CoverCloudWalk"
  },
  {
    id: "glass_planet",
    title: "玻璃星球",
    artist: "RoyM实验室",
    album: "午夜频率",
    duration: 48.8,
    coverAsset: "CoverGlassPlanet"
  },
  {
    id: "summer_radio",
    title: "夏末电台",
    artist: "林间电波",
    album: "潮汐来信",
    duration: 45.69,
    coverAsset: "CoverSummerRadio"
  },
  {
    id: "moonlight",
    title: "月光失眠",
    artist: "NOVA",
    album: "漂浮日记",
    duration: 52.82,
    coverAsset: "CoverMoonlight"
  },
  {
    id: "city_slowmo",
    title: "城市慢镜头",
    artist: "RoyM实验室",
    album: "午夜频率",
    duration: 44.77,
    coverAsset: "CoverCitySlowmo"
  },
  {
    id: "backlight",
    title: "逆光飞行",
    artist: "林间电波",
    album: "潮汐来信",
    duration: 50.81,
    coverAsset: "CoverBacklight"
  }
];

const VALID_QUALITIES = new Set(["128k", "320k", "flac", "flac24bit"]);

function json(res, status, payload) {
  const body = JSON.stringify(payload, null, 2);
  res.writeHead(status, {
    "Content-Type": "application/json; charset=utf-8",
    "Content-Length": Buffer.byteLength(body),
    "Cache-Control": "no-store",
    "Access-Control-Allow-Origin": "*"
  });
  res.end(body);
}

function notFound(res, message = "Not found") {
  json(res, 404, { error: message });
}

function normalize(value) {
  return String(value || "")
    .normalize("NFKC")
    .toLowerCase()
    .replace(/\s+/g, "");
}

function findTrack(id) {
  return CATALOG.find((track) => track.id === id);
}

function itemFor(track) {
  return {
    id: track.id,
    title: track.title,
    artist: track.artist,
    album: track.album,
    cover: `/covers/${track.id}.jpg`,
    duration: track.duration
  };
}

function sourceDocument(req) {
  const rawHost = String(req.headers.host || `localhost:${PRIMARY_PORT}`);
  let hostname = rawHost;
  if (hostname.startsWith("[")) {
    hostname = hostname.slice(0, hostname.indexOf("]") + 1);
  } else {
    hostname = hostname.split(":")[0];
  }
  const mirrors = [
    {
      name: "主线路",
      baseURL: `http://${hostname}:${PRIMARY_PORT}`
    }
  ];
  if (BACKUP_PORT > 0) {
    mirrors.push({
      name: "备用线路",
      baseURL: `http://${hostname}:${BACKUP_PORT}`
    });
  }
  return {
    schemaVersion: 1,
    id: "my-cloud-library",
    name: "客厅云端曲库",
    version: "1.0.0",
    author: "RoyM Demo Server",
    description: "由 server/server.js 提供的参考音源，含主备线路与自动选路测试数据",
    icon: "externaldrive.connected.to.line.below",
    tintHex: "#FF7A59",
    qualities: ["128k", "320k", "flac", "flac24bit"],
    headers: {
      Accept: "application/json"
    },
    mirrors,
    endpoints: {
      health: {
        method: "GET",
        path: "/health"
      },
      search: {
        method: "GET",
        path: "/api/search",
        query: {
          q: "{query}",
          limit: "{limit}"
        },
        itemsPath: "data.items",
        fields: {
          id: "id",
          title: "title",
          artist: "artist",
          album: "album",
          cover: "cover",
          duration: "duration",
          durationUnit: "seconds"
        }
      },
      stream: {
        method: "GET",
        path: "/api/stream/{id}",
        query: {
          quality: "{quality}"
        },
        urlPath: "data.url"
      },
      lyric: {
        method: "GET",
        path: "/api/lyric/{id}",
        lyricPath: "data.lyric",
        translationPath: "data.translation"
      }
    }
  };
}

function searchItems(searchParams) {
  const query = normalize(searchParams.get("q"));
  const limit = Math.min(50, Math.max(1, Number(searchParams.get("limit") || 20)));
  const items = CATALOG.filter((track) => {
    if (!query) return true;
    return (
      normalize(track.title).includes(query) ||
      normalize(track.artist).includes(query) ||
      normalize(track.album).includes(query)
    );
  }).slice(0, limit);
  return items.map(itemFor);
}

function serveCover(req, res, id) {
  const track = findTrack(id);
  if (!track) return notFound(res, "Unknown cover");
  const file = path.join(ASSETS_DIR, `${track.coverAsset}.imageset`, "cover.jpg");
  serveStaticFile(req, res, file, "image/jpeg");
}

function serveLyricFile(req, res, id) {
  const track = findTrack(id);
  if (!track) return notFound(res, "Unknown lyric");
  const file = path.join(LYRICS_DIR, `lyric_${track.id}.lrc`);
  fs.readFile(file, "utf8", (error, lyric) => {
    if (error) {
      return json(res, 200, { data: { lyric: "", translation: null } });
    }
    json(res, 200, {
      data: {
        lyric,
        translation: null
      }
    });
  });
}

function serveAudio(req, res, id) {
  const track = findTrack(id);
  if (!track) return notFound(res, "Unknown track");
  const file = path.join(AUDIO_DIR, `demo_${track.id}.mp3`);
  serveStaticFile(req, res, file, "audio/mpeg");
}

function serveStaticFile(req, res, file, contentType) {
  fs.stat(file, (statError, stat) => {
    if (statError || !stat.isFile()) {
      return notFound(res, "File not found");
    }

    const range = req.headers.range;
    const baseHeaders = {
      "Content-Type": contentType,
      "Accept-Ranges": "bytes",
      "Cache-Control": "public, max-age=3600",
      "Access-Control-Allow-Origin": "*"
    };

    if (!range) {
      res.writeHead(200, { ...baseHeaders, "Content-Length": stat.size });
      if (req.method === "HEAD") return res.end();
      return fs.createReadStream(file).pipe(res);
    }

    const match = /^bytes=(\d*)-(\d*)$/.exec(range);
    if (!match) {
      res.writeHead(416, { ...baseHeaders, "Content-Range": `bytes */${stat.size}` });
      return res.end();
    }

    let start;
    let end;
    if (match[1] === "") {
      const suffixLength = Number(match[2] || 0);
      if (!Number.isFinite(suffixLength) || suffixLength <= 0) {
        res.writeHead(416, { ...baseHeaders, "Content-Range": `bytes */${stat.size}` });
        return res.end();
      }
      start = Math.max(0, stat.size - suffixLength);
      end = stat.size - 1;
    } else {
      start = Number(match[1]);
      end = match[2] === "" ? stat.size - 1 : Number(match[2]);
    }

    if (!Number.isFinite(start) || !Number.isFinite(end) || start > end || start >= stat.size) {
      res.writeHead(416, { ...baseHeaders, "Content-Range": `bytes */${stat.size}` });
      return res.end();
    }

    end = Math.min(end, stat.size - 1);
    res.writeHead(206, {
      ...baseHeaders,
      "Content-Range": `bytes ${start}-${end}/${stat.size}`,
      "Content-Length": end - start + 1
    });
    if (req.method === "HEAD") return res.end();
    fs.createReadStream(file, { start, end }).pipe(res);
  });
}

function createMirror(label, port, delayMs, isPrimary) {
  const server = http.createServer((req, res) => {
    const chunks = [];
    req.on("data", (chunk) => chunks.push(chunk));
    req.on("end", () => {
      // OPTIONS is answered immediately for browser-based clients.
      if (req.method === "OPTIONS") {
        res.writeHead(204, {
          "Access-Control-Allow-Origin": "*",
          "Access-Control-Allow-Methods": "GET,HEAD,OPTIONS",
          "Access-Control-Allow-Headers": "*"
        });
        return res.end();
      }

      let requestURL;
      try {
        requestURL = new URL(req.url, `http://${req.headers.host || "localhost"}`);
      } catch {
        return json(res, 400, { error: "Bad URL" });
      }

      const pathname = decodeURIComponent(requestURL.pathname);
      const started = Date.now();

      const delayed = () => {
        if (delayMs > 0) {
          setTimeout(respond, delayMs);
        } else {
          respond();
        }
      };

      const respond = () => {
        const elapsed = Date.now() - started;
        console.log(`[${label}:${port}] ${req.method} ${pathname}${requestURL.search} (${elapsed}ms)`);

        // Simulated primary outage for failover testing.
        if (isPrimary && PRIMARY_DOWN && pathname !== "/" && pathname !== "/source.json") {
          return json(res, 503, { error: "Primary mirror is intentionally unavailable" });
        }

        // Convenience: import the generated source document directly from the app.
        if (pathname === "/source.json" || pathname === "/roym-source.json") {
          return json(res, 200, sourceDocument(req));
        }

        if (pathname === "/" ) {
          return json(res, 200, {
            name: "RoyMMusic reference music API",
            mirror: label,
            tracks: CATALOG.length,
            sourceConfig: "/source.json",
            endpoints: [
              "/health",
              "/api/search?q=海&limit=20",
              "/api/stream/{id}?quality=320k",
              "/api/lyric/{id}",
              "/covers/{id}.jpg",
              "/media/{id}.mp3"
            ]
          });
        }

        if (pathname === "/health") {
          return json(res, 200, {
            ok: true,
            mirror: label,
            delayMs,
            time: new Date().toISOString()
          });
        }

        if (pathname === "/api/search") {
          return json(res, 200, {
            data: {
              items: searchItems(requestURL.searchParams)
            }
          });
        }

        const streamMatch = /^\/api\/stream\/([^/]+)$/.exec(pathname);
        if (streamMatch) {
          const track = findTrack(streamMatch[1]);
          if (!track) return notFound(res, "Unknown track");
          const quality = requestURL.searchParams.get("quality") || "320k";
          if (!VALID_QUALITIES.has(quality)) {
            return json(res, 400, { error: `Unsupported quality: ${quality}` });
          }
          const host = req.headers.host || `localhost:${port}`;
          return json(res, 200, {
            data: {
              url: `http://${host}/media/${track.id}.mp3`,
              quality,
              mirror: label
            }
          });
        }

        const lyricMatch = /^\/api\/lyric\/([^/]+)$/.exec(pathname);
        if (lyricMatch) {
          return serveLyricFile(req, res, lyricMatch[1]);
        }

        const coverMatch = /^\/covers\/([^/]+)\.jpg$/.exec(pathname);
        if (coverMatch) {
          return serveCover(req, res, coverMatch[1]);
        }

        const mediaMatch = /^\/media\/([^/]+)\.mp3$/.exec(pathname);
        if (mediaMatch) {
          return serveAudio(req, res, mediaMatch[1]);
        }

        return notFound(res);
      };

      delayed();
    });
  });

  server.on("error", (error) => {
    console.error(`[${label}] failed to start on port ${port}: ${error.message}`);
    process.exitCode = 1;
  });

  return server;
}

function printStartup() {
  console.log("");
  console.log("RoyMMusic reference music API");
  console.log("──────────────────────────────────────────────");
  console.log(`Catalog: ${CATALOG.length} tracks (served from RoyMMusic/Resources/Demo)`);
  console.log("");
  console.log(`  Primary mirror  http://<your-LAN-IP>:${PRIMARY_PORT}  (${PRIMARY_DELAY_MS} ms, label "主线路")`);
  if (BACKUP_PORT > 0) {
    console.log(`  Backup mirror   http://<your-LAN-IP>:${BACKUP_PORT}  (${BACKUP_DELAY_MS} ms, label "备用线路")`);
  }
  console.log("");
  console.log(`  Import config:  http://<your-LAN-IP>:${PRIMARY_PORT}/source.json`);
  console.log("  In the iOS app: 音源 → 添加音源 → 从链接导入 → 粘贴上面的地址");
  console.log("");
  if (PRIMARY_DOWN) {
    console.log("  PRIMARY_DOWN=1 is active: the primary mirror returns HTTP 503 so you can test failover.");
    console.log("");
  }
  console.log("Press Ctrl+C to stop.");
  console.log("");
}

const servers = [createMirror("主线路", PRIMARY_PORT, PRIMARY_DELAY_MS, true)];
if (BACKUP_PORT > 0 && BACKUP_PORT !== PRIMARY_PORT) {
  servers.push(createMirror("备用线路", BACKUP_PORT, BACKUP_DELAY_MS, false));
}

let listening = 0;
for (const server of servers) {
  server.listen(server === servers[0] ? PRIMARY_PORT : BACKUP_PORT, HOST, () => {
    listening += 1;
    if (listening === servers.length) {
      printStartup();
    }
  });
}

process.on("SIGINT", () => {
  console.log("\nStopping mirrors…");
  for (const server of servers) server.close();
  setTimeout(() => process.exit(0), 80);
});
