/**
 * zilu 的分发 Worker —— 把 R2 里的产物发出去。
 *
 * 只有一个域名：zilu.ljh.sh
 *
 *   GET /index.json                      索引：有哪些模块、哪些产物
 *   GET /zilu/<模块>/<产物>               产物
 *   GET /rockspec/<名字>-<版本>.rockspec  luarocks 的清单
 *
 * 产物不在 GitHub —— Release 每个仓上限 1000 个，矩阵放不下。
 * R2 的 key 是扁平的，这里只做一层转发。
 */

interface Env {
	BUCKET: R2Bucket;
}

const CONTENT_TYPES: Record<string, string> = {
	".so": "application/octet-stream",
	".dll": "application/octet-stream",
	".dylib": "application/octet-stream",
	".zip": "application/zip",
	".gz": "application/gzip",
	".json": "application/json; charset=utf-8",
	".rockspec": "text/plain; charset=utf-8",
};

function contentType(key: string): string {
	const dot = key.lastIndexOf(".");
	if (dot < 0) return "application/octet-stream";
	return CONTENT_TYPES[key.slice(dot)] ?? "application/octet-stream";
}

export default {
	async fetch(request: Request, env: Env): Promise<Response> {
		const url = new URL(request.url);
		const key = decodeURIComponent(url.pathname.replace(/^\/+/, ""));

		if (request.method !== "GET" && request.method !== "HEAD") {
			return new Response("method not allowed", { status: 405 });
		}

		if (key === "") {
			return new Response(index(env), {
				headers: { "content-type": "text/plain; charset=utf-8" },
			});
		}

		const object = await env.BUCKET.get(key);
		if (!object) {
			return new Response("not found: " + key, { status: 404 });
		}

		const headers = new Headers();
		object.writeHttpMetadata(headers);
		headers.set("content-type", contentType(key));
		// 产物内容不变，按内容哈希的 ETag 走强缓存
		headers.set("cache-control", "public, max-age=3600");

		return new Response(object.body, { headers });
	},
} satisfies ExportedHandler<Env>;

/// 首页：把索引里有什么说清楚
function index(env: Env): string {
	return [
		"zilu —— 用 Zig 写的 Lua 库",
		"",
		"索引：/index.json",
		"产物：/zilu/<模块>/<lua版本>-<系统>-<架构>.<ext>",
		"清单：/rockspec/<名字>-<版本>.rockspec",
		"",
		"装：zilu install zilu-csv",
	].join("\n");
}
