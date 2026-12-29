import { common } from '@kit.AbilityKit';
import { promptAction, router } from '@kit.ArkUI';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { pasteboard } from '@kit.BasicServicesKit';
import {
  formatSourceLogClock,
  formatSourceLogDateTime,
  SourceCallLog,
  SourceLogStore,
  SourceScriptLogItem,
  statusLabel
} from '../utils/SourceLogStore';

interface FilterChipItem {
  key: string;
  label: string;
}

const FILTER_CHIPS: FilterChipItem[] = [
  { key: 'all', label: '全部' },
  { key: 'search', label: '搜索' },
  { key: 'detail', label: '详情' },
  { key: 'download', label: '下载' },
  { key: 'lyric', label: '歌词' },
  { key: 'cover', label: '封面' },
  { key: 'home', label: '首页' },
  { key: 'load', label: '加载脚本' },
  { key: 'error', label: '失败' }
];

function opLabel(op: string): string {
  switch (op) {
    case 'search':
      return '搜索';
    case 'detail':
      return '详情/试听';
    case 'cover':
      return '封面';
    case 'lyric':
      return '歌词';
    case 'download':
      return '下载解析';
    case 'home':
      return '首页';
    case 'load':
      return '加载脚本';
    default:
      return op;
  }
}

function statusColor(status: string): string {
  if (status === 'success') {
    return '#2E7D32';
  }
  if (status === 'error') {
    return '#C62828';
  }
  return '#EF6C00';
}

function statusBgColor(status: string): string {
  if (status === 'success') {
    return '#E8F5E9';
  }
  if (status === 'error') {
    return '#FDECEA';
  }
  return '#FFF3E0';
}

function logLevelColor(level: string): string {
  if (level === 'error') {
    return '#C62828';
  }
  if (level === 'warn') {
    return '#E65100';
  }
  if (level === 'http') {
    return '#1565C0';
  }
  if (level === 'info') {
    return '#0A59F7';
  }
  return '#666666';
}

function briefPreview(text: string): string {
  const compact: string = text.replace(/\s+/g, ' ').trim();
  return compact.length > 100 ? compact.substring(0, 100) + '…' : compact;
}

function formatLogsForCopy(logs: SourceScriptLogItem[]): string {
  const lines: string[] = [];
  for (const log of logs) {
    lines.push(`${formatSourceLogDateTime(log.time)} [${log.level}] ${log.message}`);
  }
  return lines.join('\n');
}

function copyTextToClipboard(text: string, toastMessage: string = '已复制'): void {
  try {
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
    pasteboard.getSystemPasteboard().setData(data).then(() => {
      promptAction.showToast({ message: toastMessage });
    }).catch(() => {
      promptAction.showToast({ message: '复制失败' });
    });
  } catch (e) {
    promptAction.showToast({ message: '复制失败' });
  }
}

function fileNameStamp(): string {
  const d = new Date();
  const p2 = (v: number): string => v < 10 ? '0' + v : String(v);
  return `${d.getFullYear()}${p2(d.getMonth() + 1)}${p2(d.getDate())}_` +
    `${p2(d.getHours())}${p2(d.getMinutes())}${p2(d.getSeconds())}`;
}

@Component
struct DetailTextBlock {
  @Prop title: string = '';
  @Prop content: string = '';
  @Prop accentColor: string = '#333333';

  build() {
    Column({ space: 6 }) {
      Row() {
        Text(this.title)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.accentColor)
          .layoutWeight(1)
        Button('复制')
          .height(26)
          .fontSize(11)
          .padding({ left: 10, right: 10 })
          .backgroundColor('#EDF4FF')
          .fontColor('#0A59F7')
          .enabled(this.content.length > 0)
          .onClick(() => {
            copyTextToClipboard(this.content, `${this.title}已复制`);
          })
      }
      .width('100%')

      Text(this.content.length > 0 ? this.content : '（空）')
        .width('100%')
        .fontSize(11)
        .fontColor('#333333')
        .copyOption(CopyOptions.LocalDevice)
        .padding(8)
        .backgroundColor('#F6F7F9')
        .borderRadius(6)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .margin({ top: 10 })
  }
}

@Component
struct SourceCallCard {
  @ObjectLink item: SourceCallLog;
  @Prop @Watch('onExpandSignal') expandSignal: string = '';
  @State expanded: boolean = false;

  onExpandSignal(): void {
    if (this.expandSignal.startsWith('open:')) {
      this.expanded = true;
    } else if (this.expandSignal.startsWith('close:')) {
      this.expanded = false;
    }
  }

  build() {
    Column() {
      Column({ space: 6 }) {
        Row({ space: 8 }) {
          Text(opLabel(this.item.op))
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.item.kind === 'load' ? '#555555' : '#0A59F7')
            .padding({ left: 8, right: 8, top: 3, bottom: 3 })
            .backgroundColor(this.item.kind === 'load' ? '#F2F4F7' : '#EDF4FF')
            .borderRadius(6)
          Text(statusLabel(this.item.status))
            .fontSize(11)
            .fontColor(statusColor(this.item.status))
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .backgroundColor(statusBgColor(this.item.status))
            .borderRadius(4)
          Text(this.item.sourceName.length > 0 ? this.item.sourceName : '')
            .fontSize(11)
            .fontColor('#888888')
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(`${this.item.durationMs()} ms`)
            .fontSize(11)
            .fontColor(this.item.status === 'running' ? '#EF6C00' : '#666666')
          SymbolGlyph(this.expanded ? $r('sys.symbol.chevron_down') : $r('sys.symbol.chevron_right'))
            .fontSize(16)
            .fontColor(['#999999'])
        }
        .width('100%')

        Column({ space: 2 }) {
          Text('调用时间：' + formatSourceLogDateTime(this.item.startTime))
            .fontSize(12)
            .fontColor('#444444')
            .width('100%')
          Text('返回时间：' + (this.item.endTime > 0 ?
            formatSourceLogDateTime(this.item.endTime) : '执行中（尚未返回）'))
            .fontSize(12)
            .fontColor(this.item.endTime > 0 ? '#444444' : '#EF6C00')
            .width('100%')
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)

        if (!this.expanded) {
          Text(briefPreview(this.item.requestData))
            .fontSize(11)
            .fontColor('#888888')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
      }
      .width('100%')
      .padding(12)
      .alignItems(HorizontalAlign.Start)
      .onClick(() => {
        this.expanded = !this.expanded;
      })

      if (this.expanded) {
        Column() {
          Divider().strokeWidth(0.5).color('#EEEEEE')

          DetailTextBlock({
            title: '调用数据（入参）',
            content: this.item.requestData,
            accentColor: '#333333'
          })

          DetailTextBlock({
            title: this.item.status === 'error' ? '返回数据（错误信息）' : '返回数据',
            content: this.item.status === 'running' ? '脚本尚未返回…' : this.item.responseData,
            accentColor: this.item.status === 'error' ? '#C62828' : '#2E7D32'
          })

          Row() {
            Text(`脚本日志（${this.item.logs.length} 条）`)
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor('#333333')
              .layoutWeight(1)
            if (this.item.logs.length > 0) {
              Button('复制日志')
                .height(26)
                .fontSize(11)
                .padding({ left: 10, right: 10 })
                .backgroundColor('#EDF4FF')
                .fontColor('#0A59F7')
                .onClick(() => {
                  copyTextToClipboard(formatLogsForCopy(this.item.logs), '脚本日志已复制');
                })
            }
          }
          .width('100%')
          .margin({ top: 12, bottom: 6 })

          if (this.item.logs.length === 0) {
            Text('脚本执行期间没有 console 打印或 HTTP 日志。脚本内可直接使用 console.log(...) 或 ctx.log(...) 输出日志。')
              .fontSize(11)
              .fontColor('#999999')
              .width('100%')
          } else {
            Column({ space: 6 }) {
              ForEach(this.item.logs, (log: SourceScriptLogItem, index: number) => {
                Column({ space: 3 }) {
                  Row({ space: 6 }) {
                    Text(formatSourceLogClock(log.time))
                      .fontSize(10)
                      .fontColor('#888888')
                    Text(`[${log.level}]`)
                      .fontSize(10)
                      .fontColor(logLevelColor(log.level))
                      .fontWeight(FontWeight.Medium)
                  }
                  .width('100%')
                  Text(log.message)
                    .fontSize(11)
                    .fontColor(log.level === 'error' ? '#C62828' : '#333333')
                    .width('100%')
                    .copyOption(CopyOptions.LocalDevice)
                }
                .width('100%')
                .alignItems(HorizontalAlign.Start)
                .padding(6)
                .backgroundColor(log.level === 'error' ? '#FFF5F5' : '#F8F9FB')
                .borderRadius(4)
              }, (log: SourceScriptLogItem, index: number) => `${index}_${log.time}`)
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }
        }
        .width('100%')
        .padding({ left: 12, right: 12, bottom: 12 })
        .alignItems(HorizontalAlign.Start)
      }
    }
    .width('100%')
    .backgroundColor(Color.White)
    .borderRadius(10)
    .clip(true)
  }
}

/** 数据源执行日志页：从「我的 → 数据源配置 → 数据源执行日志」进入。 */
@Entry
@Component
struct SourceLogPage {
  @StorageProp('safeAreaLeftVp') safeLeft: number = 0;
  @StorageProp('safeAreaRightVp') safeRight: number = 0;
  @StorageProp('safeAreaTopVp') safeTop: number = 0;
  @StorageProp('safeAreaBottomVp') safeBottom: number = 0;

  @State calls: SourceCallLog[] = [];
  @State generalLogs: SourceScriptLogItem[] = [];
  @State filter: string = 'all';
  @State showGeneralLogs: boolean = false;
  @State expandSignal: string = '';

  private context: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
  private timer: number = -1;
  private expandCounter: number = 0;
  private storeListener: () => void = () => {
    this.reload();
  };

  aboutToAppear(): void {
    SourceLogStore.init(this.context).then(() => {
      this.reload();
    });
    SourceLogStore.addListener(this.storeListener);
    this.reload();
    this.timer = setInterval(() => {
      for (let i = 0; i < this.calls.length; i++) {
        if (this.calls[i].status === 'running') {
          this.calls = SourceLogStore.getCallsDesc();
          break;
        }
      }
    }, 1000);
  }

  aboutToDisappear(): void {
    SourceLogStore.removeListener(this.storeListener);
    if (this.timer !== -1) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  private reload(): void {
    this.calls = SourceLogStore.getCallsDesc();
    this.generalLogs = SourceLogStore.getGeneralLogs();
  }

  private filteredCalls(): SourceCallLog[] {
    if (this.filter === 'all') {
      return this.calls;
    }
    const result: SourceCallLog[] = [];
    for (let i = 0; i < this.calls.length; i++) {
      const item: SourceCallLog = this.calls[i];
      if (this.filter === 'error') {
        if (item.status === 'error') {
          result.push(item);
        }
      } else if (item.op === this.filter) {
        result.push(item);
      }
    }
    return result;
  }

  private async confirmClear(): Promise<void> {
    try {
      const res = await promptAction.showDialog({
        title: '清空执行日志',
        message: '确定清空全部数据源执行日志吗？',
        buttons: [
          { text: '清空', color: '#C62828' },
          { text: '取消', color: '#666666' }
        ]
      });
      if (res.index === 0) {
        SourceLogStore.clear();
        this.reload();
        promptAction.showToast({ message: '已清空执行日志' });
      }
    } catch (e) {
      // 弹窗取消不处理
    }
  }

  private async exportLogs(): Promise<void> {
    if (this.calls.length === 0 && this.generalLogs.length === 0) {
      promptAction.showToast({ message: '暂无日志可导出' });
      return;
    }
    try {
      const options: picker.DocumentSaveOptions = {
        newFileNames: [`jingwei_source_logs_${fileNameStamp()}.log`]
      };
      const documentPicker = new picker.DocumentViewPicker(this.context);
      const urls: string[] = await documentPicker.save(options);
      if (!urls || urls.length === 0) {
        return;
      }
      const content: string = SourceLogStore.buildExportText();
      const file = fs.openSync(urls[0],
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, content);
      } finally {
        fs.closeSync(file);
      }
      promptAction.showToast({ message: '日志已导出' });
    } catch (e) {
      const msg: string = e instanceof Error ? e.message : JSON.stringify(e);
      promptAction.showToast({ message: '导出失败：' + msg });
    }
  }

  build() {
    Column() {
      // 顶部标题栏
      Row() {
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.arrow_left'))
            .fontSize(22)
            .fontColor(['#333333'])
        }
        .width(40)
        .height(40)
        .backgroundColor('#F2F4F7')
        .accessibilityText('返回')
        .onClick(() => {
          router.back();
        })

        Text('数据源执行日志')
          .fontSize(18)
          .fontWeight(FontWeight.Medium)
          .fontColor('#222222')
          .margin({ left: 12 })
          .layoutWeight(1)

        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.arrow_clockwise'))
            .fontSize(20)
            .fontColor(['#0A59F7'])
        }
        .width(40)
        .height(40)
        .backgroundColor('#EDF4FF')
        .accessibilityText('刷新日志')
        .onClick(() => {
          this.reload();
          promptAction.showToast({ message: '已刷新' });
        })
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 8, bottom: 6 })

      // 筛选栏
      Scroll() {
        Row({ space: 8 }) {
          ForEach(FILTER_CHIPS, (chip: FilterChipItem) => {
            Text(chip.label)
              .fontSize(12)
              .fontColor(this.filter === chip.key ? '#FFFFFF' : '#444444')
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .backgroundColor(this.filter === chip.key ? '#0A59F7' : '#EDF0F5')
              .borderRadius(14)
              .onClick(() => {
                this.filter = chip.key;
              })
          }, (chip: FilterChipItem) => chip.key)
        }
        .padding({ left: 12, right: 12 })
      }
      .width('100%')
      .height(36)
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .align(Alignment.Start)

      // 操作栏
      Row({ space: 6 }) {
        Text(this.filter === 'all' ?
          `共 ${this.calls.length} 次记录` : `${this.filteredCalls().length}/${this.calls.length} 次记录`)
          .fontSize(12)
          .fontColor('#777777')
          .layoutWeight(1)
        Button('展开')
          .height(28)
          .fontSize(12)
          .padding({ left: 8, right: 8 })
          .backgroundColor('#F2F4F7')
          .fontColor('#333333')
          .onClick(() => {
            this.expandSignal = `open:${++this.expandCounter}`;
          })
        Button('收起')
          .height(28)
          .fontSize(12)
          .padding({ left: 8, right: 8 })
          .backgroundColor('#F2F4F7')
          .fontColor('#333333')
          .onClick(() => {
            this.expandSignal = `close:${++this.expandCounter}`;
          })
        Button('导出')
          .height(28)
          .fontSize(12)
          .padding({ left: 8, right: 8 })
          .backgroundColor('#EDF4FF')
          .fontColor('#0A59F7')
          .onClick(() => {
            this.exportLogs();
          })
        Button('清空')
          .height(28)
          .fontSize(12)
          .padding({ left: 8, right: 8 })
          .backgroundColor('#FDECEA')
          .fontColor('#C62828')
          .onClick(() => {
            this.confirmClear();
          })
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 4, bottom: 4 })

      Text('记录脚本调用的开始/返回时间、入参、返回结果、console 打印及 HTTP 请求；Cookie 已自动脱敏。')
        .fontSize(11)
        .fontColor('#999999')
        .padding({ left: 12, right: 12, bottom: 6 })
        .width('100%')

      List({ space: 8 }) {
        if (this.generalLogs.length > 0) {
          ListItem() {
            Column({ space: 6 }) {
              Row() {
                Text(`脚本全局输出（未归属单次调用，${this.generalLogs.length} 条）`)
                  .fontSize(12)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#555555')
                  .layoutWeight(1)
                SymbolGlyph(this.showGeneralLogs ? $r('sys.symbol.chevron_down') : $r('sys.symbol.chevron_right'))
                  .fontSize(16)
                  .fontColor(['#999999'])
              }
              .width('100%')
              .onClick(() => {
                this.showGeneralLogs = !this.showGeneralLogs;
              })
              if (this.showGeneralLogs) {
                ForEach(this.generalLogs, (log: SourceScriptLogItem, index: number) => {
                  Text(`${formatSourceLogClock(log.time)} [${log.level}] ${log.message}`)
                    .fontSize(11)
                    .fontColor(log.level === 'error' ? '#C62828' : '#333333')
                    .width('100%')
                    .copyOption(CopyOptions.LocalDevice)
                }, (log: SourceScriptLogItem, index: number) => `${index}_${log.time}`)
              }
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .padding(12)
            .backgroundColor('#FFFDF5')
            .borderRadius(10)
          }
        }

        if (this.filteredCalls().length === 0) {
          ListItem() {
            Column({ space: 8 }) {
              Text(this.calls.length === 0 ? '暂无数据源执行日志' : '当前筛选条件下没有日志')
                .fontSize(14)
                .fontColor('#888888')
              if (this.calls.length === 0) {
                Text('在首页加载/搜索、试听、下载或切换数据源后，这里会自动记录脚本执行情况。点击上方按钮可实时刷新或导出日志。')
                  .fontSize(12)
                  .fontColor('#AAAAAA')
                  .textAlign(TextAlign.Center)
                  .width('85%')
              }
            }
            .width('100%')
            .padding({ top: 48, bottom: 48 })
            .alignItems(HorizontalAlign.Center)
          }
        }

        ForEach(this.filteredCalls(), (item: SourceCallLog) => {
          ListItem() {
            SourceCallCard({
              item: item,
              expandSignal: this.expandSignal
            })
          }
        }, (item: SourceCallLog) => item.id)
      }
      .width('100%')
      .layoutWeight(1)
      .padding({ left: 12, right: 12, bottom: 12 })
      .edgeEffect(EdgeEffect.Spring)
    }
    .width('100%')
    .height('100%')
    .padding({
      left: this.safeLeft,
      right: this.safeRight,
      top: this.safeTop,
      bottom: this.safeBottom
    })
    .backgroundColor('#F5F7FA')
  }
}
