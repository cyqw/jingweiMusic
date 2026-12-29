/**
 * 4列2行（2*4）音乐卡片：当前歌词 / 下一句歌词 / 歌手 / 播控按钮。
 */
const cardStorage2x4: LocalStorage = new LocalStorage();

@Entry(cardStorage2x4)
@Component
struct MusicCard2x4 {
  @LocalStorageProp('currentLyric') currentLyric: string = '未在播放';
  @LocalStorageProp('nextLyric') nextLyric: string = '暂无歌词';
  @LocalStorageProp('singer') singer: string = '精卫音乐';
  @LocalStorageProp('playing') playingFlag: string = '0';

  @Builder
  cardButton(icon: Resource, method: string) {
    Button({ type: ButtonType.Circle }) {
      SymbolGlyph(icon)
        .fontSize(20)
        .fontColor(['#FFFFFF'])
    }
    .width(36)
    .height(36)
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
        .fontSize(20)
        .fontColor(['#FFFFFF'])
    }
    .width(36)
    .height(36)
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
      Text(this.currentLyric)
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor('#31C27C')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .textAlign(TextAlign.Center)

      Text(this.nextLyric)
        .fontSize(14)
        .fontColor('#D9FFFFFF')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .textAlign(TextAlign.Center)
        .margin({ top: 6 })

      Text(this.singer)
        .fontSize(12)
        .fontColor('#99FFFFFF')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .textAlign(TextAlign.Center)
        .margin({ top: 6 })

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
    .padding({ left: 14, right: 14, top: 14, bottom: 14 })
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
