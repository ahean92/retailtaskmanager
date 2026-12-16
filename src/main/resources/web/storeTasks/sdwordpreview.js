(function () {
    if (window.sdWordPreviewInstalled) return;
    window.sdWordPreviewInstalled = true;

    var downloadSuffix = '.downloadTaskFile';
    var previewSuffix = '.previewBoardWordFile';

    function extensionOf(link) {
        var explicit = link.getAttribute('data-extension');
        if (explicit) return explicit.toLowerCase();
        var match = link.textContent.trim().match(/\.([a-z0-9]+)\s*$/i);
        return match ? match[1].toLowerCase() : '';
    }

    function isWordFile(link) {
        var extension = extensionOf(link);
        return extension === 'doc' || extension === 'docx';
    }

    function attachmentUrls(link) {
        if (link.dataset.sdPreviewUnavailable) return null;

        var downloadUrl = link.dataset.sdDownloadHref || link.href;
        var url = new URL(downloadUrl, window.location.href);
        if (url.pathname.slice(-downloadSuffix.length) !== downloadSuffix) {
            console.error('Не удалось определить адрес предпросмотра Word:', downloadUrl);
            link.dataset.sdPreviewUnavailable = 'true';
            return null;
        }

        link.dataset.sdDownloadHref = downloadUrl;
        url.pathname = url.pathname.slice(0, -downloadSuffix.length) + previewSuffix;
        return { download: downloadUrl, preview: url.href };
    }

    function fileNameOf(link) {
        return link.getAttribute('data-file-name') || link.textContent.trim();
    }

    function addIcon(element, iconClass) {
        var icon = document.createElement('i');
        icon.className = 'bi ' + iconClass;
        icon.setAttribute('aria-hidden', 'true');
        element.appendChild(icon);
    }

    function decorateAttachment(item, link) {
        if (item.querySelector('.sd-word-preview-actions') || !isWordFile(link)) return;

        var urls = attachmentUrls(link);
        if (!urls) return;

        var fileName = fileNameOf(link);
        var actions = document.createElement('div');
        actions.className = 'sd-word-preview-actions';
        actions.setAttribute('role', 'group');
        actions.setAttribute('aria-label', 'Действия с файлом');

        var preview = document.createElement('a');
        preview.className = 'sd-word-preview-action';
        preview.href = urls.preview;
        preview.target = '_blank';
        preview.rel = 'noopener noreferrer';
        preview.title = 'Предпросмотр';
        preview.setAttribute('aria-label', 'Предпросмотр ' + fileName);
        addIcon(preview, 'bi-eye');

        var download = document.createElement('a');
        download.className = 'sd-word-preview-action';
        download.href = urls.download;
        download.download = fileName;
        download.title = 'Скачать';
        download.setAttribute('aria-label', 'Скачать ' + fileName);
        addIcon(download, 'bi-download');

        link.classList.add('sd-word-previewable');
        link.href = urls.preview;
        link.target = '_blank';
        link.rel = 'noopener noreferrer';
        item.classList.add('sd-word-attachment');
        actions.appendChild(preview);
        actions.appendChild(download);
        item.appendChild(actions);
    }

    function decorateFromEvent(event) {
        var target = event.target;
        var item = target && target.closest ? target.closest('.cmt-files li') : null;
        if (!item) return;
        var link = item.querySelector('a.cmt-attachment-file');
        if (link) decorateAttachment(item, link);
    }

    document.addEventListener('pointerover', decorateFromEvent, true);
    document.addEventListener('focusin', decorateFromEvent, true);

    document.addEventListener('click', function (event) {
        var target = event.target;
        var link = target && target.closest ? target.closest('a.cmt-attachment-file') : null;
        if (!link || !link.closest('.cmt-files') || !isWordFile(link)) return;

        var urls = attachmentUrls(link);
        if (!urls) return;
        link.href = urls.preview;
        link.target = '_blank';
        link.rel = 'noopener noreferrer';
    }, true);
}());
