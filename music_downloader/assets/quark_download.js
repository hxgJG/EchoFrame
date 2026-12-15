// The share selectors are also used by gequbao-quark-extension/content/quark.js.
(function (sharePath, mayDownload) {
  const isPan = location.origin === 'https://pan.quark.cn';
  const isAccount = ['https://uop.quark.cn', 'https://account.quark.cn'].includes(location.origin);
  if ((!isPan && !isAccount) || !document.body) return 'loading';

  const visible = (element) => element?.getClientRects().length &&
    getComputedStyle(element).visibility === 'visible';
  const loginText = /扫码登录|手机号登录|登录夸克|登录后下载|请先登录/;
  const dialogs = [...document.querySelectorAll('[role="dialog"], .ant-modal-content')].filter(visible);
  if (dialogs.some((dialog) => loginText.test(dialog.innerText)) ||
      ((isAccount || /^\/(?:login|signin)(?:\/|$)/i.test(location.pathname)) &&
        loginText.test(document.body.innerText))) return 'login';
  if (dialogs.some((dialog) => /下载客户端|打开夸克客户端|客户端中下载/.test(dialog.innerText))) return 'client';
  if (!isPan) return 'loading';
  if (location.pathname.replace(/\/$/, '') !== sharePath) {
    return document.readyState === 'complete' && /^\/(?:list)?\/?$/.test(location.pathname)
      ? 'home' : 'loading';
  }
  if (/分享已取消|分享[^\n]*失效|文件已删除|链接不存在|文件不存在/.test(document.body.innerText)) return 'expired';

  // The signed address of the file, captured from the site's own download request.
  const signed = signedDownload();
  if (signed) return `download:${signed}`;

  if (!mayDownload) return 'waiting';
  if (dialogs.length) return 'loading';

  const rows = [...document.querySelectorAll('tbody tr.ant-table-row')].filter(visible);
  const download = document.querySelector('.share-download');
  if (!rows.length || !visible(download)) return 'loading';
  const filename = rows[0].querySelector('.filename-text')?.textContent.trim();
  if (!filename) return 'loading';
  if (rows.length !== 1 || !/\.mp3$/i.test(filename)) return 'ambiguous';
  const row = rows[0];
  const checkbox = row.querySelector('input.ant-checkbox-input[type="checkbox"]');
  if (!visible(checkbox) || checkbox.disabled) return 'loading';
  // Ant Design keeps the selection in component state. A checked box alone does not
  // mean the download button sees a selection, so wait for the selected row class.
  if (!row.classList.contains('ant-table-row-selected')) {
    const wrapper = row.querySelector('label.ant-checkbox-wrapper, .ant-checkbox-wrapper') || checkbox;
    wrapper.click();
    return 'loading';
  }
  if (!checkbox.checked) {
    checkbox.click();
    return 'loading';
  }
  if (download.disabled || download.getAttribute('aria-disabled') === 'true') return 'loading';
  captureSignedDownload();
  download.click();
  return 'clicked';

  // WebKit blocks the navigation the site opens for its download, so record the
  // address the page receives and let the app fetch the file instead.
  function captureSignedDownload() {
    if (window.__lumioCapture) return;
    window.__lumioCapture = true;
    window.__lumioSignedUrl = '';
    const record = (text) => {
      try {
        const data = JSON.parse(text);
        const entries = Array.isArray(data?.data) ? data.data : [data?.data];
        for (const entry of entries) {
          if (entry && typeof entry.download_url === 'string') window.__lumioSignedUrl = entry.download_url;
        }
      } catch (_) {
        // Not the download response.
      }
    };
    const matches = (url) => /\/1\/clouddrive\/file\/download/.test(String(url || ''));
    const open = XMLHttpRequest.prototype.open;
    XMLHttpRequest.prototype.open = function (method, url) {
      this.__lumioUrl = url;
      return open.apply(this, arguments);
    };
    const send = XMLHttpRequest.prototype.send;
    XMLHttpRequest.prototype.send = function () {
      this.addEventListener('load', () => {
        if (matches(this.__lumioUrl)) record(this.responseText);
      });
      return send.apply(this, arguments);
    };
    const originalFetch = window.fetch;
    window.fetch = function (...args) {
      const url = typeof args[0] === 'string' ? args[0] : args[0]?.url;
      return originalFetch.apply(this, args).then((response) => {
        if (matches(url)) response.clone().text().then(record).catch(() => {});
        return response;
      });
    };
  }

  function signedDownload() {
    const raw = window.__lumioSignedUrl;
    if (typeof raw !== 'string' || !raw) return '';
    try {
      const url = new URL(raw);
      const host = url.hostname;
      const trusted = ['quark.cn', 'uc.cn', 'alicdn.com', 'aliyuncs.com']
        .some((suffix) => host === suffix || host.endsWith(`.${suffix}`));
      return url.protocol === 'https:' && !url.username && !url.password && trusted ? url.href : '';
    } catch (_) {
      return '';
    }
  }
})