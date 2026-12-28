import Foundation
import WebKit

struct BrowserMedia {
  let title: String?
  let urls: [URL]
  let titlesByURL: [URL: String]

  @MainActor static func inspect(_ page: WebPage, source: URL) async throws -> Self {
    let site = source.platform
    let isX = site?.id == "x.com"
    let raw =
      try await page.callJavaScript(
        script, arguments: ["site": site?.id ?? ""], contentWorld: isX ? .page : .defaultClient
      ) as? [String: Any]
    let candidates = raw?["titles"] as? [String] ?? []
    let title = candidates.lazy.compactMap { MediaName.clean($0, site: site) }.first
    let urls = (raw?["media"] as? [String] ?? []).compactMap(webURL).filter {
      if isX {
        return $0.scheme == "https" && $0.host == "video.twimg.com" && $0.port == nil
          && $0.pathExtension == "mp4"
      }
      return !youtube($0) && !["m3u8", "mpd"].contains($0.pathExtension.lowercased())
    }
    var titlesByURL = [URL: String]()
    for pair in raw?["labels"] as? [[String]] ?? [] where pair.count == 2 {
      if let url = webURL(pair[0]), urls.contains(url),
        let label = MediaName.clean(pair[1], site: site)
      {
        titlesByURL[url] = label
      }
    }
    return Self(title: title, urls: urls, titlesByURL: titlesByURL)
  }

  static let script = #"""
    const visible = element => {
      const r = element.getBoundingClientRect();
      return r.width > 0 && r.height > 0 && r.top < innerHeight && r.bottom > 0;
    };
    const players = Array.from(document.querySelectorAll('video,audio')).slice(0,60);
    const rank = v => (v.paused ? 0 : 1) + (visible(v) ? 2 : 0);
    players.sort((a,b) => rank(b)-rank(a));
    const media = new Set(), titles = [], labels = new Map();
    function title(s) {
      if (typeof s === 'string' && s.trim()) titles.push(s.trim().slice(0,1500));
    }
    function add(s, label) {
      if (typeof s !== 'string' || s.length > 8192 || !/^https?:\/\//i.test(s) || media.size>=50) return;
      media.add(s);
      if (typeof label === 'string' && label.trim() && !labels.has(s)) labels.set(s,label.trim().slice(0,1500));
    }
    if (site === 'x.com') {
      const status = location.pathname.match(/\/status\/(\d+)/)?.[1];
      for (const v of players) {
        const article = v.closest('article');
        if (!status && (!visible(v) || v !== players[0])) continue;
        // X renders a blob URL. The player also carries a progressive file and its owning post.
        let fiber, owner, file;
        for (let e=v; e && e!==document.body && !fiber; e=e.parentElement) {
          const key = Object.keys(e).find(k=>k.startsWith('__reactFiber')||k.startsWith('__reactInternalInstance'));
          if (key) fiber=e[key];
        }
        for (let i=0; fiber && i<24; i++,fiber=fiber.return) {
          const p=fiber.memoizedProps;
          if (typeof p?.progressiveSrc==='string') file ||= p.progressiveSrc;
          owner ||= p?.tweet?.rest_id;
        }
        owner ||= article?.querySelector('a[href*="/status/"] time')?.parentElement?.pathname?.match(/\/status\/(\d+)/)?.[1];
        if (status && String(owner)!==status) continue;
        const id=v.poster?.match(/\/(?:amplify_video|ext_tw_video)_thumb\/(\d+)\//)?.[1];
        for(const url of [file,v.currentSrc,v.src]) {
          if (/^https:\/\/video\.twimg\.com\/.*\.mp4(?:\?|$)/.test(url) && (!id || url.includes('/'+id+'/'))) add(url);
        }
        title(article?.querySelector('[data-testid="tweetText"]')?.innerText);
      }
      title(document.title);
      if (status) title(location.pathname.split('/')[1]+' · '+status);
    } else {
      const selectors = {
        'youtube.com':'ytd-watch-metadata h1 yt-formatted-string, ytm-slim-video-metadata-section-renderer h2, h1',
        'bilibili.com':'h1.video-title, .video-info-title, h1',
        'douyin.com':'[data-e2e="video-desc"], [data-e2e="video-title"], [data-e2e="detail-video-info"]',
        'xiaohongshu.com':'#detail-title, .note-content .title, #detail-desc',
        'instagram.com':'article h1, article header + div h2',
        'tiktok.com':'[data-e2e="browse-video-desc"], [data-e2e="video-desc"]',
        'vimeo.com':'[data-testid="video-title"]',
        'twitch.tv':'[data-a-target="stream-title"], [data-a-target="video-title"]',
        'reddit.com':'shreddit-post[post-title], h1',
        'weibo.com':'.wbpro-feed-ogText, [class*="detail_wbtext"], [class*="Feed_body"]',
        'youku.com':'.video-title h1, h1',
        'facebook.com':'[role="article"] [data-ad-preview="message"]',
        'soundcloud.com':'.soundTitle__title, .playbackSoundBadge__titleLink',
        'dailymotion.com':'[data-testid="video-title"], h1',
        'pinterest.com':'[data-test-id="pin-title"], h1'
      };
      const first = players[0], scope = first?.closest('article, [role="article"], shreddit-post, [data-e2e="feed-active-video"]');
      const selector = selectors[site];
      if(selector) {
        const el=scope?.matches(selector) ? scope : (scope||document).querySelector(selector);
        let caption=el?.getAttribute('post-title') || el?.innerText;
        if (site==='douyin.com') caption=caption?.trim().split('\n')[0];
        if (site==='weibo.com') caption=caption?.match(/【(.{3,100}?)】/)?.[1] || caption;
        title(caption);
      }
      if(site==='vimeo.com') title(document.querySelector('meta[property="og:title"]')?.content);
      title(first?.title);
      title(navigator.mediaSession?.metadata?.title);
      for (const v of players) {
        if(scope && !scope.contains(v))continue;
        const label = v.title || v.getAttribute('aria-label') || v.closest('figure')?.querySelector('figcaption')?.innerText;
        add(v.currentSrc,label);
        add(v.src,label);
        for(const s of v.querySelectorAll('source'))add(s.src,label);
      }
      const scoped = scope && players.some(v=>!scope.contains(v));
      if(!scoped) for(const node of Array.from(document.querySelectorAll('script[type="application/ld+json"]')).slice(0,5)){
        if(node.textContent.length>200000)continue;
        let item;
        try {item=JSON.parse(node.textContent)} catch {continue}
        const video=[item].flat().concat(item?.['@graph']||[]).find(o=>o?.['@type']==='VideoObject');
        if(video && (!media.size || media.has(video.contentUrl))) {
          title(video.name);
          add(video.contentUrl,video.name);
        }
      }
      title(document.querySelector('meta[property="og:title"]')?.content);
      title(document.querySelector('meta[name="twitter:title"]')?.content);
      title(document.title);
      if (!scoped) for(const el of document.querySelectorAll('meta[property^="og:video"],meta[property="og:audio"]')){
        if(/\.(mp4|mov|m4a|mp3|m4v)([?#]|$)/i.test(el.content))add(el.content);
      }
    }
    return {titles:titles.slice(0,15),media:[...media],labels:[...labels]};
    """#
}
