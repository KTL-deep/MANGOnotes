using Windows.Data.Pdf;
using Windows.Storage.Streams;

internal static class PdfPreview
{
    internal static async Task<object> Render(string base64, int index, int maxEdge)
    {
        if (base64.Length > 35_000_000) throw new IOException("PDF exceeds the preview limit.");
        using var source = new InMemoryRandomAccessStream();
        using (var writer = new DataWriter(source))
        {
            writer.WriteBytes(Convert.FromBase64String(base64));
            await writer.StoreAsync();
            writer.DetachStream();
        }
        source.Seek(0);
        var document = await PdfDocument.LoadFromStreamAsync(source);
        if (index < 0 || index >= document.PageCount) throw new IOException("PDF page does not exist.");
        using var page = document.GetPage((uint)index);
        var edge = Math.Clamp(maxEdge, 64, 1600);
        var longest = Math.Max(page.Size.Width, page.Size.Height);
        if (!(longest > 0) || !double.IsFinite(longest)) throw new IOException("Invalid PDF page size.");
        var width = (uint)Math.Clamp(Math.Round(page.Size.Width / longest * edge), 1, edge);
        var height = (uint)Math.Clamp(Math.Round(page.Size.Height / longest * edge), 1, edge);
        using var image = new InMemoryRandomAccessStream();
        await page.RenderToStreamAsync(image, new PdfPageRenderOptions {
            DestinationWidth = width,
            DestinationHeight = height,
            BitmapEncoderId = Windows.Graphics.Imaging.BitmapEncoder.PngEncoderId,
        });
        image.Seek(0);
        using var reader = new DataReader(image);
        var number = checked((uint)image.Size);
        if (number > 12_000_000 || await reader.LoadAsync(number) != number)
            throw new IOException("Unable to read PDF preview.");
        var png = new byte[number];
        reader.ReadBytes(png);
        return new { pageCount = document.PageCount, data = Convert.ToBase64String(png) };
    }
}
