/**
 * 1行*2列 音乐卡片：第一行歌名，第二行上一曲/播放暂停/下一曲。
 * 卡片进程只负责展示与发事件，播放控制由 call 事件交给主应用 EntryAbility。
 */
const cardStorage1x2: LocalStorage = new LocalStorage();

@Entry(cardStorage1x2)
@Component
struct MusicCard1x2 {
  @LocalStorageProp('title') cardTitle: string = '未在播放';
  @LocalStorageProp('playing') playingFlag: string = '0';

  @Builder
  cardButton(icon: Resource, method: string) {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph(icon)
        .fontSize(16)
        .fontColor(['#FFFFFF'])
    }
    .width(28)
    .height(28)
    .backgroundColor('#33FFFFFF')
    .onClick(() => {
      postCardAction(this, {
        action: 'call',
        abilityName: 'EntryAbility',
        params: {
          'method': method
        }
      });
    })
  }

  @Builder
  playPauseButton() {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph(this.playingFlag === '1' ? $r('sys.symbol.pause') : $r('sys.symbol.play_fill'))
        .fontSize(16)
        .fontColor(['#FFFFFF'])
    }
    .width(28)
    .height(28)
    .backgroundColor('#33FFFFFF')
    .onClick(() => {
      postCardAction(this, {
        action: 'call',
        abilityName: 'EntryAbility',
        params: {
          'method': 'togglePlayPause'
        }
      });
    })
  }

  build() {
    Column() {
      Text(this.cardTitle)
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor('#FFFFFF')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .textAlign(TextAlign.Start)

      Row() {
        this.cardButton($r('sys.symbol.backward_end_fill'), 'playPrevious')
        this.playPauseButton()
        this.cardButton($r('sys.symbol.forward_end_fill'), 'playNext')
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)
    }
    .width('100%')
    .height('100%')
    .padding({ left: 14, right: 14, top: 6, bottom: 6 })
    .justifyContent(FlexAlign.SpaceBetween)
    .backgroundColor('#F01B1B1D')
    .borderRadius(16)
    .onClick(() => {
      postCardAction(this, {
        action: 'router',
        abilityName: 'EntryAbility',
        params: {
          'target': 'local'
        }
      });
    })
  }
}
