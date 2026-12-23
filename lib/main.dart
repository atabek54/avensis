import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:excel/excel.dart' as excel_lib;
import 'package:file_picker/file_picker.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const StokSayimApp());
}

class StokSayimApp extends StatelessWidget {
  const StokSayimApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Stok Sayım',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        useMaterial3: true,
      ),
      home: const StockCounterScreen(),
    );
  }
}

class ProductItem {
  final String code;
  final String name;
  int miktar1;
  int miktar2;
  List<String> subItems; // Eklenen alt kodlar (Örn: ["001", "002"])

  ProductItem({
    required this.code,
    required this.name,
    required this.miktar1,
    required this.miktar2,
    List<String>? subItems,
  }) : subItems = subItems ?? [];

  Map<String, dynamic> toJson() => {
        'code': code,
        'name': name,
        'miktar1': miktar1,
        'miktar2': miktar2,
        'subItems': subItems,
      };

  factory ProductItem.fromJson(Map<String, dynamic> json) {
    List<String> subs = (json['subItems'] as List<dynamic>?)
            ?.map((e) => e.toString())
            .toList() ??
        [];
    int m1 = json['miktar1'] ?? 0;

    return ProductItem(
      code: json['code'] ?? '',
      name: json['name'] ?? '',
      miktar1: subs.isNotEmpty ? subs.length : m1,
      miktar2: json['miktar2'] ?? 0,
      subItems: subs,
    );
  }
}

class StockCounterScreen extends StatefulWidget {
  const StockCounterScreen({super.key});

  @override
  State<StockCounterScreen> createState() => _StockCounterScreenState();
}

class _StockCounterScreenState extends State<StockCounterScreen> {
  List<ProductItem> products = [];
  bool isDeleteMode = false;
  bool isTorchOn = false; 
  int palletScanCount = 0; // Palet Sayacı

  DateTime? _lastScanTime;
  static const Duration _scanCooldown = Duration(milliseconds: 2000);
  static const Duration _defaultSnackDuration = Duration(milliseconds: 2600);

  final MobileScannerController scannerController = MobileScannerController();
  final AudioPlayer _successPlayer = AudioPlayer();

  void _showSnack(
    String message, {
    Color? backgroundColor,
    Duration? duration,
    bool aboveModal = false,
  }) {
    if (!mounted) return;

    final messenger = ScaffoldMessenger.of(this.context);
    final media = MediaQuery.of(this.context);

    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: backgroundColor,
        duration: duration ?? _defaultSnackDuration,
        behavior: SnackBarBehavior.floating,
        margin: aboveModal
            ? EdgeInsets.fromLTRB(16, media.padding.top + 12, 16, media.size.height * 0.50)
            : const EdgeInsets.fromLTRB(16, 0, 16, 16),
      ),
    );
  }

  Future<void> _playSuccessSound() async {
    try {
      await _successPlayer.stop();
      await _successPlayer.setAsset('assets/trink.mp3');
      await _successPlayer.setVolume(1.0);
      await _successPlayer.play();
    } catch (_) {}
  }

  void _triggerSuccessFeedback() {
    _playSuccessSound();
    HapticFeedback.mediumImpact();
  }

  void _triggerErrorFeedback() {
    HapticFeedback.vibrate();
  }

  String? _findLowestMissingSubCode(List<String> subItems) {
    final values = subItems
        .map((e) => int.tryParse(e))
        .whereType<int>()
        .where((n) => n > 0)
        .toSet();

    if (values.isEmpty) return null;

    final maxValue = values.reduce(max);
    for (int i = 1; i <= maxValue; i++) {
      if (!values.contains(i)) {
        return i.toString().padLeft(3, '0');
      }
    }

    return null;
  }

  String? _validateSubCodeForAdd(ProductItem product, String subCode) {
    final parsed = int.tryParse(subCode);
    if (parsed == null) {
      return 'Hata: Alt kod sadece sayısal olmalı (001, 002, ...).';
    }

    if (parsed <= 0) {
      return 'Hata: Alt kod 001 ve üzeri olmalı.';
    }

    if (product.subItems.contains(subCode)) {
      return 'Hata: $subCode alt kodu bu üründe zaten var!';
    }

    if (product.miktar2 > 0) {
      if (parsed > product.miktar2) {
        final maxCode = product.miktar2.toString().padLeft(3, '0');
        return 'Hata: Alt kod limiti aşıldı. En yüksek izinli alt kod: $maxCode';
      }

      if (product.subItems.length >= product.miktar2) {
        return 'Hata: Bu ürün için hedef tamamlandı (${product.miktar2}).';
      }
    }

    return null;
  }

  @override
  void initState() {
    super.initState();
    _loadSavedData();
  }

  @override
  void dispose() {
    scannerController.dispose();
    _successPlayer.dispose();
    super.dispose();
  }

  // LocalStorage - Yükleme
  Future<void> _loadSavedData() async {
    final prefs = await SharedPreferences.getInstance();
    final String? savedJson = prefs.getString('saved_products');
    final int? savedCount = prefs.getInt('pallet_scan_count');

    if (savedJson != null) {
      final List<dynamic> decoded = jsonDecode(savedJson);
      setState(() {
        products = decoded.map((e) => ProductItem.fromJson(e)).toList();
      });
    }

    if (savedCount != null) {
      setState(() {
        palletScanCount = savedCount < 0 ? 0 : savedCount;
      });
    }
  }

  // LocalStorage - Kaydetme
  Future<void> _saveData() async {
    final prefs = await SharedPreferences.getInstance();
    final String encoded = jsonEncode(products.map((e) => e.toJson()).toList());
    await prefs.setString('saved_products', encoded);
    await prefs.setInt('pallet_scan_count', palletScanCount < 0 ? 0 : palletScanCount);
  }

 
  // Sayacı Onay Sorarak Sıfırlama
  void _resetPalletCounter() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.orange),
            SizedBox(width: 8),
            Text('Sayaç Sıfırla'),
          ],
        ),
        content: const Text('Sayacı sıfırlamak istediğinize emin misiniz?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('İptal'),
          ),
          ElevatedButton(
            onPressed: () {
              setState(() {
                palletScanCount = 0;
              });
              _saveData();
              Navigator.pop(ctx);
              _showSnack(
                'Sayaç sıfırlandı.',
                duration: const Duration(seconds: 2),
              );
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            child: const Text('Sıfırla'),
          ),
        ],
      ),
    );
  }

  // Hücre Verisini Yalnızca Temiz Metin Olarak Ayıklayan Fonksiyon
  String _extractCellValue(dynamic cell) {
    if (cell == null) return '';

    dynamic val = (cell is excel_lib.Data) ? cell.value : cell;
    if (val == null) return '';

    String result = '';

    if (val is excel_lib.TextCellValue) {
      try {
        result = val.value.text!;
      } catch (_) {
        result = val.value.toString();
      }
    } else if (val is excel_lib.IntCellValue) {
      result = val.value.toString();
    } else if (val is excel_lib.DoubleCellValue) {
      num numVal = val.value;
      result = (numVal == numVal.toInt()) ? numVal.toInt().toString() : numVal.toString();
    } else if (val is excel_lib.FormulaCellValue) {
      result = val.formula;
    } else {
      result = val.toString();
    }

    result = result
        .replaceAll('\u00A0', ' ')
        .replaceAll('\uFEFF', '')
        .replaceAll('\r', '')
        .replaceAll('\n', ' ')
        .trim();

    if (result.startsWith('Data(') ||
        result.startsWith('Instance of') ||
        result.contains('CellValue(') ||
        result.toLowerCase() == 'null' ||
        result.toLowerCase() == 'undefined') {
      return '';
    }

    return result;
  }

  int _extractIntValue(dynamic cell) {
    String str = _extractCellValue(cell);
    if (str.isEmpty) return 0;
    double? d = double.tryParse(str.replaceAll(',', '.'));
    if (d != null) return d.toInt();

    final match = RegExp(r'-?\d+[\.,]?\d*').firstMatch(str);
    if (match != null) {
      final parsed = double.tryParse(match.group(0)!.replaceAll(',', '.'));
      if (parsed != null) return parsed.toInt();
    }

    return 0;
  }

  String _normalizeHeader(String value) {
    final lower = value.trim().toLowerCase();
    return lower
        .replaceAll('ı', 'i')
        .replaceAll('İ', 'i')
        .replaceAll('ş', 's')
        .replaceAll('ğ', 'g')
        .replaceAll('ü', 'u')
        .replaceAll('ö', 'o')
        .replaceAll('ç', 'c')
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll('-', '')
        .replaceAll('_', '');
  }

  Map<String, int>? _detectColumnsFromHeader(List<String> headerCells) {
    int findByKeywords(List<String> keywords) {
      for (int i = 0; i < headerCells.length; i++) {
        final cell = _normalizeHeader(headerCells[i]);
        if (cell.isEmpty) continue;
        for (final key in keywords) {
          if (cell.contains(key)) return i;
        }
      }
      return -1;
    }

    final codeCol = findByKeywords(['kod', 'code', 'urunkodu', 'hcod', 'hkod']);
    final nameCol = findByKeywords(['isim', 'ad', 'name', 'urunadi', 'urunismi', 'productname']);
    if (codeCol == -1 || nameCol == -1) return null;

    int m2Col = findByKeywords(['miktar2', 'hedef', 'qty2']);
    int m1Col = findByKeywords(['miktar1', 'miktar', 'adet', 'sayim', 'qty']);

    if (m1Col == m2Col) {
      m2Col = -1;
    }

    return {
      'code': codeCol,
      'name': nameCol,
      'm1': m1Col,
      'm2': m2Col,
    };
  }

  bool _isValidProduct(String code, String name) {
    String c = code.trim().toLowerCase();
    String n = name.trim().toLowerCase();

    if (c.isEmpty ||
        c == '0' ||
        c == '0.0' ||
        c == 'null' ||
        c == 'undefined' ||
        c.length < 2) {
      return false;
    }

    if (c.contains('[content_types]') ||
        n.contains('[content_types]') ||
        c.contains('.xml') ||
        n.contains('.xml') ||
        c.contains('worksheets') ||
        c.contains('docprops') ||
        c.contains('rel') ||
        (c == 'pk' && n.contains('content'))) {
      return false;
    }

    if (c == 'kod' ||
        c == 'hkod' ||
        c == 'code' ||
        c == 'urunkodu' ||
        c == 'productcode' ||
        c == 'urun' ||
        c == 'ürünkodu' ||
        c == 'ürün') {
      return false;
    }

    if (n == 'isim' ||
        n == 'ad' ||
        n == 'name' ||
        n == 'productname' ||
        n == 'ürünismi' ||
        n == 'urunismi') {
      return false;
    }

    return true;
  }

  List<List<String>> _parseCsvOrText(List<int> bytes) {
    String content;
    try {
      content = utf8.decode(bytes);
    } catch (_) {
      content = latin1.decode(bytes);
    }

    String delimiter = ';';
    if (content.contains('\t')) {
      delimiter = '\t';
    } else {
      int semicolons = ';'.allMatches(content).length;
      int commas = ','.allMatches(content).length;
      if (commas > semicolons) delimiter = ',';
    }

    List<List<String>> rows = [];
    List<String> lines = const LineSplitter().convert(content);

    for (var line in lines) {
      if (line.trim().isEmpty) continue;

      List<String> cols = line.split(delimiter).map((e) {
        String s = e.trim();
        if (s.startsWith('"') && s.endsWith('"') && s.length >= 2) {
          s = s.substring(1, s.length - 1);
        }
        return s.trim();
      }).toList();

      rows.add(cols);
    }
    return rows;
  }

  // Dosya İçe Aktarma
  Future<void> _importExcel() async {
    bool? confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.red),
            SizedBox(width: 8),
            Text('Uyarı!'),
          ],
        ),
        content: const Text(
          'Yeni bir Excel dosyası yüklediğinizde önceki bütün sayım verileri ve sayaç SIFIRLANACAKTIR.\n\nDevam etmek istiyor musunuz?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('İptal'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            child: const Text('Evet, Devam Et'),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      final List<PlatformFile> files = await FilePicker.pickFiles(
        type: FileType.any,
      );

      if (files.isNotEmpty) {
        final PlatformFile fileObj = files.single;
        final Uint8List bytes = await fileObj.readAsBytes();

        if (bytes.isEmpty) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Dosya içeriği okunamadı!')),
            );
          }
          return;
        }

        String fileName = fileObj.name.toLowerCase();
        bool isExcelExtension = fileName.endsWith('.xlsx') || fileName.endsWith('.xls');
        bool isZipBinary = bytes.length >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4B;

        List<ProductItem> loadedProducts = [];
        int cleanedRowsCount = 0;

        try {
          var excel = excel_lib.Excel.decodeBytes(bytes);
          for (var table in excel.tables.keys) {
            var rows = excel.tables[table]?.rows;
            if (rows == null || rows.isEmpty) continue;

            int startRow = 0;
            int codeCol = 0;
            int nameCol = 1;
            int m1Col = 2;
            int m2Col = 3;

            final headerScanLimit = min(5, rows.length);
            for (int i = 0; i < headerScanLimit; i++) {
              final headerCells = rows[i].map((c) => _extractCellValue(c)).toList();
              final detected = _detectColumnsFromHeader(headerCells);
              if (detected != null) {
                codeCol = detected['code']!;
                nameCol = detected['name']!;
                m1Col = detected['m1'] ?? -1;
                m2Col = detected['m2'] ?? -1;
                startRow = i + 1;
                break;
              }
            }

            for (int rowIndex = startRow; rowIndex < rows.length; rowIndex++) {
              final row = rows[rowIndex];
              if (row.isEmpty) continue;

              String code = _extractCellValue(row.length > codeCol ? row[codeCol] : null);
              String name = row.length > nameCol ? _extractCellValue(row[nameCol]) : '';

              int m1 = (m1Col >= 0 && row.length > m1Col) ? _extractIntValue(row[m1Col]) : 0;
              int m2 = (m2Col >= 0 && row.length > m2Col) ? _extractIntValue(row[m2Col]) : 0;

              if (!_isValidProduct(code, name)) {
                cleanedRowsCount++;
                continue;
              }

              if (name.isEmpty) name = 'İsimsiz Ürün';

              List<String> initialSubItems = [];
              for (int i = 1; i <= m1; i++) {
                initialSubItems.add(i.toString().padLeft(3, '0'));
              }

              loadedProducts.add(ProductItem(
                code: code,
                name: name,
                miktar1: m1,
                miktar2: m2,
                subItems: initialSubItems,
              ));
            }

            if (loadedProducts.isNotEmpty) break;
          }
        } catch (_) {}

        if (loadedProducts.isEmpty && !isExcelExtension && !isZipBinary) {
          List<List<String>> textRows = _parseCsvOrText(bytes);

          int startRow = 0;
          int codeCol = 0;
          int nameCol = 1;
          int m1Col = 2;
          int m2Col = 3;

          final headerScanLimit = min(5, textRows.length);
          for (int i = 0; i < headerScanLimit; i++) {
            final detected = _detectColumnsFromHeader(textRows[i]);
            if (detected != null) {
              codeCol = detected['code']!;
              nameCol = detected['name']!;
              m1Col = detected['m1'] ?? -1;
              m2Col = detected['m2'] ?? -1;
              startRow = i + 1;
              break;
            }
          }

          for (int rowIndex = startRow; rowIndex < textRows.length; rowIndex++) {
            final row = textRows[rowIndex];
            if (row.isEmpty) continue;

            String code = row.length > codeCol ? row[codeCol].trim() : '';
            String name = row.length > nameCol ? row[nameCol].trim() : '';
            int m1 = (m1Col >= 0 && row.length > m1Col) ? _extractIntValue(row[m1Col]) : 0;
            int m2 = (m2Col >= 0 && row.length > m2Col) ? _extractIntValue(row[m2Col]) : 0;

            if (!_isValidProduct(code, name)) {
              cleanedRowsCount++;
              continue;
            }

            if (name.isEmpty) name = 'İsimsiz Ürün';

            List<String> initialSubItems = [];
            for (int i = 1; i <= m1; i++) {
              initialSubItems.add(i.toString().padLeft(3, '0'));
            }

            loadedProducts.add(ProductItem(
              code: code,
              name: name,
              miktar1: m1,
              miktar2: m2,
              subItems: initialSubItems,
            ));
          }
        }

        if (loadedProducts.isEmpty) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Geçerli ürün bulunamadı! Dosya formatını kontrol edin.'),
                backgroundColor: Colors.orange,
              ),
            );
          }
          return;
        }

        setState(() {
          products = loadedProducts;
          palletScanCount = 0;
        });
        await _saveData();

        if (mounted) {
          showDialog(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Row(
                children: [
                  Icon(Icons.check_circle, color: Colors.green),
                  SizedBox(width: 8),
                  Text('Excel Yüklendi'),
                ],
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('• Eklenen Ürün Sayısı: ${loadedProducts.length}',
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                  const SizedBox(height: 8),
                  Text('• Temizlenen Boş Satır: $cleanedRowsCount',
                      style: const TextStyle(color: Colors.grey)),
                  const SizedBox(height: 8),
                  const Text('• Sayaç Sıfırlandı: 0',
                      style: TextStyle(color: Colors.indigo, fontWeight: FontWeight.bold)),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Tamam'),
                ),
              ],
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Dosya okuma hatası: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  // Excel Dışa Aktarma
  Future<void> _exportAndShareExcel() async {
    if (products.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Paylaşılacak veri bulunamadı!')),
      );
      return;
    }

    try {
      var excel = excel_lib.Excel.createExcel();

      excel.rename('Sheet1', 'Sayım_Listesi');
      excel_lib.Sheet sheetObject = excel['Sayım_Listesi'];

      sheetObject.appendRow([
        excel_lib.TextCellValue('Kod'),
        excel_lib.TextCellValue('İsim'),
        excel_lib.TextCellValue('Miktar'),
        excel_lib.TextCellValue('Miktar-2'),
      ]);

      for (var item in products) {
        sheetObject.appendRow([
          excel_lib.TextCellValue(item.code),
          excel_lib.TextCellValue(item.name),
          excel_lib.IntCellValue(item.subItems.length),
          excel_lib.IntCellValue(item.miktar2),
        ]);
      }

      final fileBytes = excel.save();
      if (fileBytes == null || fileBytes.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Excel dosyası oluşturulamadı!')),
        );
        return;
      }

      final directory = await getApplicationDocumentsDirectory();
      final String filePath = '${directory.path}/sayim_listesi.xlsx';
      final File file = File(filePath);

      if (await file.exists()) {
        await file.delete();
      }

      await file.writeAsBytes(fileBytes, flush: true);

      final box = context.findRenderObject() as RenderBox?;
      final Rect? sharePositionOrigin = box != null
          ? box.localToGlobal(Offset.zero) & box.size
          : null;

      await SharePlus.instance.share(
        ShareParams(
          text: 'Güncellenmiş Stok Sayım Dosyası',
          files: [
            XFile(
              filePath,
              mimeType: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
              name: 'sayim_listesi.xlsx',
            ),
          ],
          sharePositionOrigin: sharePositionOrigin,
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Paylaşım Hatası: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  // Barkod Okuma Mantığı
  void _onBarcodeScanned(String rawCode) {
    final now = DateTime.now();

    if (_lastScanTime != null && now.difference(_lastScanTime!) < _scanCooldown) {
      return;
    }
    _lastScanTime = now;

    String trimmedCode = rawCode.trim();

    ProductItem? product;
    int productIndex = -1;
    String subCode = '';

    // Ürün ana koduna göre eşleştir. Alt kod artık sabit 3 haneli değil;
    // 001, 999, 1000, 1667 ve üzeri sayısal kodlar desteklenir.
    for (int i = 0; i < products.length; i++) {
      final candidate = products[i];
      if (candidate.code.isNotEmpty && trimmedCode.startsWith(candidate.code)) {
        final candidateSubCode = trimmedCode.substring(candidate.code.length);
        final parsedSubCode = int.tryParse(candidateSubCode);

        if (parsedSubCode != null && parsedSubCode > 0 && candidateSubCode.length >= 3) {
          if (productIndex == -1 || candidate.code.length > product!.code.length) {
            product = candidate;
            productIndex = i;
            subCode = candidateSubCode;
          }
        }
      }
    }

    if (trimmedCode.length <= 3 || product == null) {
      _triggerErrorFeedback();

      String baseCode = trimmedCode.length > 3
          ? trimmedCode.substring(0, trimmedCode.length - 3)
          : trimmedCode;

      _showSnack(
        'Ürün Bulunamadı! Aranan Ana Kod: $baseCode (Barkod: $trimmedCode)',
        backgroundColor: Colors.orange,
        duration: const Duration(milliseconds: 2800),
      );
      return;
    }

    if (isDeleteMode) {
      if (product.subItems.contains(subCode)) {
        setState(() {
          product!.subItems.remove(subCode);
          product.subItems.sort((a, b) => (int.tryParse(a) ?? 0).compareTo(int.tryParse(b) ?? 0));
          product.miktar1 = product.subItems.length;
          if (palletScanCount > 0) {
            palletScanCount--;
          }
        });
        _saveData();

        _triggerSuccessFeedback();

        _showSnack(
          'Düşüldü: ${product.name} [-$subCode] (${product.miktar1}/${product.miktar2})',
          backgroundColor: Colors.red,
          duration: const Duration(milliseconds: 2200),
        );
      } else {
        _triggerErrorFeedback();
        _showSnack(
          'Hata: $subCode alt kodu bu üründe ekli değil! Çıkarılamaz.',
          backgroundColor: Colors.orange.shade900,
          duration: const Duration(milliseconds: 2800),
        );
      }
    } else {
      final String? validationError = _validateSubCodeForAdd(product, subCode);
      if (validationError != null) {
        _triggerErrorFeedback();
        _showSnack(
          validationError,
          backgroundColor: Colors.orange.shade900,
          duration: const Duration(milliseconds: 2800),
        );
      } else {
        setState(() {
          product!.subItems.add(subCode);
          product.subItems.sort((a, b) => (int.tryParse(a) ?? 0).compareTo(int.tryParse(b) ?? 0));
          product.miktar1 = product.subItems.length;
          palletScanCount++;
        });
        _saveData();

        _triggerSuccessFeedback();

        _showSnack(
          'Eklendi: ${product.name} [+$subCode] (${product.miktar1}/${product.miktar2})',
          backgroundColor: Colors.green,
          duration: const Duration(milliseconds: 2200),
        );
      }
    }
  }

  // Alt Ürünleri Gösteren Pop-Up Modal (Akıllı Manuel Ekleme Düzeltmeli)
  void _showSubItemsModal(BuildContext context, ProductItem product, int productIndex) {
    final TextEditingController manualInputController = TextEditingController();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setModalState) {
            void refreshData() {
              setModalState(() {});
              setState(() {
                product.subItems.sort((a, b) => (int.tryParse(a) ?? 0).compareTo(int.tryParse(b) ?? 0));
                product.miktar1 = product.subItems.length;
              });
              _saveData();
            }

           

            return Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.of(context).viewInsets.bottom,
                left: 16,
                right: 16,
                top: 16,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              product.code, // Modal Üstü KOD
                              style: const TextStyle(
                                  fontWeight: FontWeight.bold, fontSize: 18, color: Colors.indigo),
                            ),
                            Text(
                              product.name, // Modal Üstü İSİM
                              style: const TextStyle(color: Colors.black87, fontSize: 14),
                            ),
                          ],
                        ),
                      ),
                      Chip(
                        label: Text(
                          '${product.subItems.length} / ${product.miktar2}',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        backgroundColor: product.subItems.length >= product.miktar2 && product.miktar2 > 0
                            ? Colors.green.shade100
                            : Colors.indigo.shade50,
                      ),
                    ],
                  ),
                  const Divider(height: 20),

                 
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: manualInputController,
                          keyboardType: TextInputType.text,
                          decoration: InputDecoration(
                            labelText: 'Manuel Alt Kod (Örn: 001)',
                            hintText: 'Tüm kod veya sadece sıra no girin',
                            isDense: true,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      ElevatedButton.icon(
                        onPressed: () {
                          String input = manualInputController.text.trim();

                          if (input.isEmpty) {
                            if (product.miktar2 > 0 && product.subItems.length >= product.miktar2) {
                              _triggerErrorFeedback();
                              _showSnack(
                                'Hata: Bu ürün için hedef tamamlandı (${product.miktar2}).',
                                backgroundColor: Colors.orange.shade900,
                                duration: const Duration(milliseconds: 3200),
                                aboveModal: true,
                              );
                              return;
                            }

                            int nextNum = 1;
                            while (product.subItems.contains(nextNum.toString().padLeft(3, '0'))) {
                              nextNum++;
                            }
                            input = nextNum.toString().padLeft(3, '0');
                          } else {
                            // Kullanıcı tüm barkodu girdiyse (Örn: ABC001 -> 001)
                            if (input.toLowerCase().startsWith(product.code.toLowerCase()) &&
                                input.length > product.code.length) {
                              input = input.substring(product.code.length).trim();
                            }

                            // Sadece sayı girildiyse 3 haneye tamamla (Örn: 1 veya 01 -> 001)
                            if (RegExp(r'^\d+$').hasMatch(input)) {
                              input = int.parse(input).toString().padLeft(3, '0');
                            }
                          }

                          final String? validationError = _validateSubCodeForAdd(product, input);
                          if (validationError != null) {
                            _triggerErrorFeedback();
                            _showSnack(
                              validationError,
                              backgroundColor: Colors.orange.shade900,
                              duration: const Duration(milliseconds: 3200),
                              aboveModal: true,
                            );
                          } else {
                            product.subItems.add(input);
                            manualInputController.clear();
                            refreshData();

                            _triggerSuccessFeedback();
                            _showSnack(
                              'Eklendi: ${product.name} [+$input] (${product.miktar1}/${product.miktar2})',
                              backgroundColor: Colors.green,
                              duration: const Duration(milliseconds: 2200),
                              aboveModal: true,
                            );
                          }
                        },
                        icon: const Icon(Icons.add, size: 18),
                        label: const Text('Ekle'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.indigo,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),

                  const Text(
                    'Okutulan Alt Kodlar Listesi:',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                  ),
                  const SizedBox(height: 8),

                  Container(
                    constraints: const BoxConstraints(maxHeight: 250),
                    child: product.subItems.isEmpty
                        ? const Center(
                            child: Padding(
                              padding: EdgeInsets.all(16.0),
                              child: Text(
                                'Henüz okutulmuş alt kod yok.',
                                style: TextStyle(color: Colors.grey),
                              ),
                            ),
                          )
                        : ListView.builder(
                            shrinkWrap: true,
                            itemCount: product.subItems.length,
                            itemBuilder: (context, index) {
                              final subCode = product.subItems[index];
                              return Card(
                                margin: const EdgeInsets.symmetric(vertical: 4),
                                child: ListTile(
                                  dense: true,
                                  leading: CircleAvatar(
                                    radius: 12,
                                    backgroundColor: Colors.indigo.shade100,
                                    child: Text(
                                      '${index + 1}',
                                      style: const TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.bold,
                                          color: Colors.indigo),
                                    ),
                                  ),
                                  title: Text(
                                    '${product.code}$subCode',
                                    style: const TextStyle(
                                        fontWeight: FontWeight.w600, fontSize: 14),
                                  ),
                                  subtitle: Text('Ek Kod: $subCode'),
                                  trailing: IconButton(
                                    icon: const Icon(Icons.delete, color: Colors.red, size: 20),
                                    onPressed: () {
                                      product.subItems.removeAt(index);
                                      refreshData();
                                    },
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
                  const SizedBox(height: 16),
                ],
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final double screenWidth = MediaQuery.of(context).size.width;

    final Rect scanWindow = Rect.fromCenter(
      center: Offset(screenWidth / 2, 110),
      width: 200,
      height: 100,
    );

    int completedCount = products.where((p) => p.subItems.length >= p.miktar2 && p.miktar2 > 0).length;

    return Scaffold(
      appBar: AppBar(
        title: Text('Stok Sayım (${products.length})'),
        centerTitle: true,
        leading: IconButton(
          icon: const Icon(Icons.share),
          onPressed: _exportAndShareExcel,
          tooltip: 'Excel Paylaş',
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.file_upload),
            onPressed: _importExcel,
            tooltip: 'Dosya İçe Aktar',
          ),
        ],
      ),
      body: Column(
        children: [
          // 1. Kamera Alanı, Flaş & Sayaç
          SizedBox(
            height: MediaQuery.sizeOf(context).height /3,
            child: Stack(
              children: [
                MobileScanner(
                  controller: scannerController,
                  scanWindow: scanWindow,
                  onDetect: (capture) {
                    final List<Barcode> barcodes = capture.barcodes;
                    for (final barcode in barcodes) {
                      if (barcode.rawValue != null) {
                        _onBarcodeScanned(barcode.rawValue!);
                        break;
                      }
                    }
                  },
                ),
                Center(
                  child: Container(
                    width: 200,
                    height: 100,
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: isDeleteMode ? Colors.red : Colors.green,
                        width: 3,
                      ),
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),

                // SAĞ ÜST: FLAŞ BUTONU
                Positioned(
                  top: 12,
                  right: 12,
                  child: Container(
                    decoration: const BoxDecoration(
                      color: Colors.black54,
                      shape: BoxShape.circle,
                    ),
                    child: IconButton(
                      icon: Icon(
                        isTorchOn ? Icons.flash_on : Icons.flash_off,
                        color: isTorchOn ? Colors.amber : Colors.white,
                      ),
                      onPressed: () async {
                        try {
                          await scannerController.toggleTorch();
                          setState(() {
                            isTorchOn = !isTorchOn;
                          });
                        } catch (_) {}
                      },
                      tooltip: 'Flaş Aç/Kapat',
                    ),
                  ),
                ),
              ],
            ),
          ),

          // 2. Mod Değiştirme Switch Bar
          Container(
            height: MediaQuery.sizeOf(context).height/20,
            color: isDeleteMode ? Colors.red.shade50 : Colors.green.shade50,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Icon(
                        isDeleteMode ? Icons.remove_circle : Icons.add_circle,
                        color: isDeleteMode ? Colors.red : Colors.green,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          isDeleteMode ? 'SİLME / DÜŞME MODU (-1)' : 'SAYIM MODU (+1)',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: isDeleteMode ? Colors.red.shade900 : Colors.green.shade900,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.black87,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: Colors.amber, width: 1.2),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.numbers, color: Colors.amber, size: 14),
                          const SizedBox(width: 4),
                          Text(
                            '$palletScanCount',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                            ),
                          ),
                          IconButton(
                            constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                            padding: const EdgeInsets.only(left: 4),
                            splashRadius: 14,
                            icon: const Icon(Icons.refresh, color: Colors.white70, size: 15),
                            onPressed: _resetPalletCounter,
                            tooltip: 'Sayaç Sıfırla',
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    Switch(
                      value: isDeleteMode,
                      activeColor: Colors.red,
                      inactiveThumbColor: Colors.green,
                      onChanged: (val) => setState(() => isDeleteMode = val),
                    ),
                  ],
                ),
              ],
            ),
          ),

          // 3. Toplam ve Tamamlanan Ürün Durum Çubuğu
          Container(
            color: Colors.grey.shade200,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Toplam Ürün: ${products.length}',
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                    color: Colors.indigo,
                  ),
                ),
                Text(
                  'Tamamlanan: $completedCount / ${products.length}',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                    color: completedCount == products.length && products.isNotEmpty
                        ? Colors.green.shade800
                        : Colors.grey.shade800,
                  ),
                ),
              ],
            ),
          ),

          // 4. Ana Sayfa Ürün Listesi (Kod Başlık, İsim Altında)
          Expanded(
            child: products.isEmpty
                ? const Center(
                    child: Text(
                      'Sağ üstteki butondan dosya yükleyin.',
                      style: TextStyle(color: Colors.grey),
                    ),
                  )
                : ListView.separated(
                    itemCount: products.length,
                    separatorBuilder: (ctx, i) => const Divider(height: 1),
                    itemBuilder: (ctx, index) {
                      final item = products[index];
                      final bool isComplete = item.subItems.length >= item.miktar2 && item.miktar2 > 0;
                      final String? missingCode = _findLowestMissingSubCode(item.subItems);
                    
                      return Stack(
                        children: [
                          ListTile(
                            dense: true,
                            onTap: () => _showSubItemsModal(context, item, index),
                            title: Text(
                              item.code, // BAŞLIK: KOD
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 15,
                                color: Colors.indigo,
                              ),
                            ),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item.name, // ALTINDA: ÜRÜN İSMİ
                                  style: const TextStyle(fontSize: 13, color: Colors.black87),
                                ),
                             
                              ],
                            ),
                            trailing: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                              decoration: BoxDecoration(
                                color: isComplete
                                    ? Colors.green.shade100
                                    : (item.subItems.isNotEmpty ? Colors.blue.shade50 : Colors.grey.shade100),
                                borderRadius: BorderRadius.circular(16),
                              ),
                              child: Text(
                                '${item.subItems.length} / ${item.miktar2}',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: isComplete
                                      ? Colors.green.shade800
                                      : (item.subItems.isNotEmpty ? Colors.blue.shade900 : Colors.grey.shade800),
                                ),
                              ),
                            ),
                          ),
                          if (missingCode != null)
                            Positioned(
                              right: 8,
                              top: 4,
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: Colors.orange.shade700,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  'Eksik: $missingCode',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}