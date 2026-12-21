import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.EOFException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import org.apache.tika.extractor.EmbeddedDocumentExtractor;
import org.apache.tika.io.TikaInputStream;
import org.apache.tika.metadata.Metadata;
import org.apache.tika.parser.ParseContext;
import org.apache.tika.parser.microsoft.ooxml.OOXMLParser;
import org.apache.tika.sax.BodyContentHandler;
import org.xml.sax.ContentHandler;

/** Local pipe worker. A batch shares one JVM; each document has its own parse context. */
public final class TikaDocxReader {
    private static final int MAX_FILE_BYTES = 128 * 1024 * 1024;
    private static final int MAX_CHARACTERS = 8 * 1024 * 1024;
    private static final EmbeddedDocumentExtractor SKIP_ATTACHMENTS = new EmbeddedDocumentExtractor() {
        public boolean shouldParseEmbedded(Metadata metadata) { return false; }
        public void parseEmbedded(InputStream stream, ContentHandler handler,
                                  Metadata metadata, boolean outputHtml) { }
    };

    public static void main(String[] args) throws Exception {
        DataInputStream input = new DataInputStream(System.in);
        DataOutputStream output = new DataOutputStream(System.out);
        System.setOut(System.err);
        OOXMLParser parser = new OOXMLParser();
        while (true) {
            int length;
            try {
                length = input.readInt();
            } catch (EOFException end) {
                return;
            }
            if (length <= 0 || length > MAX_FILE_BYTES) throw new IllegalArgumentException("Invalid length");
            byte[] document = input.readNBytes(length);
            if (document.length != length) throw new EOFException();
            byte[] response;
            int status = 0;
            try (TikaInputStream stream = TikaInputStream.get(document)) {
                BodyContentHandler text = new BodyContentHandler(MAX_CHARACTERS);
                ParseContext context = new ParseContext();
                context.set(EmbeddedDocumentExtractor.class, SKIP_ATTACHMENTS);
                parser.parse(stream, text, new Metadata(), context);
                response = text.toString().strip().getBytes(StandardCharsets.UTF_8);
            } catch (Exception error) {
                status = 1;
                response = error.getClass().getSimpleName().getBytes(StandardCharsets.US_ASCII);
            }
            output.writeByte(status);
            output.writeInt(response.length);
            output.write(response);
            output.flush();
        }
    }
}
