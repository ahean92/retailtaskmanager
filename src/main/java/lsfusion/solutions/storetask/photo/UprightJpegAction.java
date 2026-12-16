package lsfusion.solutions.storetask.photo;

import lsfusion.base.file.RawFileData;
import lsfusion.server.data.sql.exception.SQLHandledException;
import lsfusion.server.language.ScriptingErrorLog;
import lsfusion.server.language.ScriptingLogicsModule;
import lsfusion.server.logics.action.controller.context.ExecutionContext;
import lsfusion.server.logics.classes.ValueClass;
import lsfusion.server.logics.property.classes.ClassPropertyInterface;
import lsfusion.server.physics.dev.integration.internal.to.InternalAction;

import javax.imageio.IIOImage;
import javax.imageio.ImageIO;
import javax.imageio.ImageWriteParam;
import javax.imageio.ImageWriter;
import javax.imageio.stream.ImageOutputStream;
import java.awt.Graphics2D;
import java.awt.RenderingHints;
import java.awt.geom.AffineTransform;
import java.awt.image.BufferedImage;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.sql.SQLException;
import java.util.Iterator;

public class UprightJpegAction extends InternalAction {

    private static final int TAG_ORIENTATION = 0x0112;
    private static final int TYPE_SHORT = 3;
    private static final float QUALITY = 0.92f;

    private final ClassPropertyInterface imageInterface;

    public UprightJpegAction(ScriptingLogicsModule LM, ValueClass... classes) {
        super(LM, classes);
        imageInterface = getOrderInterfaces().get(0);
    }

    @Override
    protected void executeInternal(ExecutionContext<ClassPropertyInterface> context)
            throws SQLException, SQLHandledException {
        Object value = context.getKeyValue(imageInterface).getValue();
        if (!(value instanceof RawFileData)) {
            return;
        }
        byte[] upright = upright(((RawFileData) value).getBytes());
        if (upright == null) {
            return;
        }
        try {
            findProperty("uprightPhotoResult[]").change(new RawFileData(upright), context);
        } catch (ScriptingErrorLog.SemanticErrorException e) {
            throw new RuntimeException(e);
        }
    }

    static byte[] upright(byte[] jpeg) {
        try {
            int orientation = exifOrientation(jpeg);
            if (orientation < 2 || orientation > 8) {
                return null;
            }
            BufferedImage source = ImageIO.read(new ByteArrayInputStream(jpeg));
            if (source == null) {
                return null;
            }
            return writeJpeg(rotate(source, orientation));
        } catch (Exception e) {
            return null;
        }
    }

    static int exifOrientation(byte[] data) {
        if (data == null || data.length < 4 || u8(data, 0) != 0xFF || u8(data, 1) != 0xD8) {
            return 0;
        }
        int pos = 2;
        while (pos + 4 <= data.length) {
            if (u8(data, pos) != 0xFF) {
                return 0;
            }
            int marker = u8(data, pos + 1);
            if (marker == 0xFF) {
                pos++;
                continue;
            }
            if (marker == 0xD9 || marker == 0xDA) {
                return 0;
            }
            if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
                pos += 2;
                continue;
            }
            int length = (u8(data, pos + 2) << 8) | u8(data, pos + 3);
            int end = pos + 2 + length;
            if (length < 2 || end > data.length) {
                return 0;
            }
            if (marker == 0xE1 && isExifHeader(data, pos + 4, end)) {
                int orientation = tiffOrientation(data, pos + 10, end);
                if (orientation != 0) {
                    return orientation;
                }
            }
            pos = end;
        }
        return 0;
    }

    private static boolean isExifHeader(byte[] data, int pos, int end) {
        return pos + 6 <= end
                && data[pos] == 'E' && data[pos + 1] == 'x' && data[pos + 2] == 'i' && data[pos + 3] == 'f'
                && data[pos + 4] == 0 && data[pos + 5] == 0;
    }

    private static int tiffOrientation(byte[] data, int start, int end) {
        if (start + 8 > end) {
            return 0;
        }
        boolean littleEndian;
        if (data[start] == 'I' && data[start + 1] == 'I') {
            littleEndian = true;
        } else if (data[start] == 'M' && data[start + 1] == 'M') {
            littleEndian = false;
        } else {
            return 0;
        }
        if (u16(data, start + 2, littleEndian) != 42) {
            return 0;
        }
        long ifdOffset = u32(data, start + 4, littleEndian);
        if (ifdOffset < 8 || ifdOffset > end - start - 2) {
            return 0;
        }
        int pos = start + (int) ifdOffset;
        int count = u16(data, pos, littleEndian);
        pos += 2;
        for (int i = 0; i < count && pos + 12 <= end; i++, pos += 12) {
            if (u16(data, pos, littleEndian) == TAG_ORIENTATION) {
                if (u16(data, pos + 2, littleEndian) != TYPE_SHORT) {
                    return 0;
                }
                return u16(data, pos + 8, littleEndian);
            }
        }
        return 0;
    }

    static BufferedImage rotate(BufferedImage source, int orientation) {
        int w = source.getWidth();
        int h = source.getHeight();
        AffineTransform transform;
        switch (orientation) {
            case 2: transform = new AffineTransform(-1, 0, 0, 1, w, 0); break;
            case 3: transform = new AffineTransform(-1, 0, 0, -1, w, h); break;
            case 4: transform = new AffineTransform(1, 0, 0, -1, 0, h); break;
            case 5: transform = new AffineTransform(0, 1, 1, 0, 0, 0); break;
            case 6: transform = new AffineTransform(0, 1, -1, 0, h, 0); break;
            case 7: transform = new AffineTransform(0, -1, -1, 0, h, w); break;
            default: transform = new AffineTransform(0, -1, 1, 0, 0, w); break;
        }
        boolean swap = orientation >= 5;
        BufferedImage target = new BufferedImage(swap ? h : w, swap ? w : h, BufferedImage.TYPE_INT_RGB);
        Graphics2D graphics = target.createGraphics();
        try {
            graphics.setRenderingHint(RenderingHints.KEY_INTERPOLATION,
                    RenderingHints.VALUE_INTERPOLATION_NEAREST_NEIGHBOR);
            graphics.drawImage(source, transform, null);
        } finally {
            graphics.dispose();
        }
        return target;
    }

    private static byte[] writeJpeg(BufferedImage image) throws IOException {
        Iterator<ImageWriter> writers = ImageIO.getImageWritersByFormatName("jpeg");
        if (!writers.hasNext()) {
            return null;
        }
        ImageWriter writer = writers.next();
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        try (ImageOutputStream stream = ImageIO.createImageOutputStream(out)) {
            writer.setOutput(stream);
            ImageWriteParam param = writer.getDefaultWriteParam();
            param.setCompressionMode(ImageWriteParam.MODE_EXPLICIT);
            param.setCompressionQuality(QUALITY);
            writer.write(null, new IIOImage(image, null, null), param);
        } finally {
            writer.dispose();
        }
        return out.toByteArray();
    }

    private static int u8(byte[] data, int pos) {
        return data[pos] & 0xFF;
    }

    private static int u16(byte[] data, int pos, boolean littleEndian) {
        return littleEndian
                ? u8(data, pos) | (u8(data, pos + 1) << 8)
                : (u8(data, pos) << 8) | u8(data, pos + 1);
    }

    private static long u32(byte[] data, int pos, boolean littleEndian) {
        return littleEndian
                ? (long) u16(data, pos, true) | ((long) u16(data, pos + 2, true) << 16)
                : ((long) u16(data, pos, false) << 16) | (long) u16(data, pos + 2, false);
    }
}
