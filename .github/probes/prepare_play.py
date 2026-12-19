"""Wire the Play test double into a generated Android debug host only."""
from pathlib import Path
from shutil import copyfile

here = Path(__file__).resolve().parent
root = here.parents[1]
activity, = (root / 'example/android/app/src/main/kotlin').rglob('MainActivity.kt')
source = activity.read_text()
original = 'class MainActivity : FlutterActivity()'
if source.count(original) != 1 or not source.rstrip().endswith(original):
    raise RuntimeError('Expected a newly generated MainActivity')
activity.write_text(source.replace(original, original + ''' {
    override fun configureFlutterEngine(flutterEngine: io.flutter.embedding.engine.FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        dev.miranda.updatekit.PlayProbe.attach(flutterEngine)
    }
}'''))
target = root / 'android/src/debug/kotlin/dev/miranda/updatekit/PlayProbe.kt'
target.parent.mkdir(parents=True, exist_ok=True)
copyfile(here / 'PlayProbe.kt.in', target)
