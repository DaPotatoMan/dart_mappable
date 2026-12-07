import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/nullability_suffix.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:collection/collection.dart';
import 'package:dart_mappable/dart_mappable.dart';

import '../../mapper_group.dart';
import '../../utils.dart';
import '../class/class_mapper_element.dart';
import 'class_mapper_param_element.dart';

class CopyParamElement {
  static Iterable<CopyParamElement> collectFrom(
    List<ClassMapperParamElement> params,
    ClassMapperElement element,
  ) sync* {
    for (var param in element.params) {
      if (param.accessor == null) {
        continue;
      }
      if (!element.copySafeParams.contains(param)) {
        continue;
      }

      ClassMapperElement? resolveElement(Element? e) {
        if (e is TypeParameterElement && e.bound != null) {
          return resolveElement(e.bound!.element);
        }

        var classTarget = element.parent.getMapperForElement(e);

        if (classTarget is! ClassMapperElement ||
            !classTarget.shouldGenerate(GenerateMethods.copy)) {
          return null;
        }
        return classTarget;
      }

      var type = _copyTypeOf(param.parameter.type);

      CopyParamElement makeCollectionConfig(int valueIndex, String name) {
        var it = type as InterfaceType;
        var itemType = it.typeArguments[valueIndex];
        var itemElement = itemType.element;

        if (itemElement is TypeParameterElement) {
          itemElement = itemElement.bound?.element;
        }

        var itemConfig = resolveElement(itemElement);

        var itemPrefixedName =
            itemConfig != null
                ? element.parent.prefixOfElement(itemConfig.element) +
                    itemConfig.uniqueClassName
                : 'Object';

        return CollectionCopyParamElement(
          parent: element.parent,
          param: param,
          name: name,
          itemName: itemPrefixedName,
          itemHasSuperElement: itemConfig?.superElement != null,
          valueIndex: valueIndex,
        );
      }

      if (type.isDartCoreList) {
        yield makeCollectionConfig(0, 'List');
      } else if (type.isDartCoreMap) {
        yield makeCollectionConfig(1, 'Map');
      } else {
        var classElement = type.element;
        var classConfig = resolveElement(classElement);

        if (classConfig != null) {
          var prefixedName =
              element.parent.prefixOfElement(classConfig.annotation.element) +
              classConfig.uniqueClassName;

          yield CopyParamElement(
            parent: element.parent,
            param: param,
            name: prefixedName,
            hasSuperElement: classConfig.superElement != null,
          );
        }
      }
    }
  }

  CopyParamElement({
    required this.parent,
    required this.param,
    required this.name,
    this.hasSubConfigs = true,
    this.hasSuperElement = false,
  });

  final MapperElementGroup parent;
  final ClassMapperParamElement param;
  final String name;
  final bool hasSubConfigs;
  final bool hasSuperElement;

  late FormalParameterElement p = param.parameter;
  late PropertyInducingElement a = param.accessor!;

  /// The type to generate copyWith for, see [_copyTypeOf].
  late DartType type = _copyTypeOf(p.type);

  String fieldTypeParamsFor(DartType t) {
    if (t case InterfaceType t) {
      return t.typeArguments
          .map((t) => ', ${parent.prefixedType(t, resolveBounds: false)}')
          .join();
    }
    if (t case TypeParameterType t) {
      return fieldTypeParamsFor(t.bound);
    }
    return '';
  }

  String get fieldTypeParams => fieldTypeParamsFor(type);

  String get invocationThen {
    if (p.type.element is! ExtensionTypeElement) {
      return '(v) => call(${param.superName}: v)';
    }
    // Cast the copied representation value back to the extension type.
    var extensionType = parent.prefixedType(p.type, withNullability: false);
    return '(v) => call(${param.superName}: v as $extensionType)';
  }

  String get subTypeParam =>
      hasSubConfigs
          ? ', ${parent.prefixedType(type, withNullability: false, resolveBounds: true, resolveBoundsDeep: false)}'
          : '';
  String get superTypeParam =>
      hasSubConfigs || hasSuperElement
          ? ', ${parent.prefixedType(type, withNullability: false)}'
          : '';

  String get invocation {
    var inv = '\$value.${a.name ?? ''}';
    var nullMod = a.type.isNullable ? '?' : '';
    if (p.type != a.type) {
      inv =
          '($inv as ${parent.prefixedType(p.type, withNullability: false)}$nullMod)';
    }
    return '$inv$nullMod.copyWith.\$chain($invocationThen)';
  }
}

class CollectionCopyParamElement extends CopyParamElement {
  CollectionCopyParamElement({
    required super.parent,
    required super.param,
    required super.name,
    required this.itemName,
    required this.itemHasSuperElement,
    required this.valueIndex,
  }) : super(hasSubConfigs: false);

  final String itemName;
  final bool itemHasSuperElement;
  final int valueIndex;

  late DartType itemType = (type as InterfaceType).typeArguments[valueIndex];
  late bool itemTypeNullable = _isPossiblyNullable(itemType);

  static bool _isPossiblyNullable(DartType t) {
    return switch (t) {
      DynamicType _ => true,
      TypeParameterType t => _isPossiblyNullable(t.bound),
      _ => t.nullabilitySuffix == NullabilitySuffix.question,
    };
  }

  late String itemTypeParam =
      ', ${parent.prefixedType(itemType, withNullability: false)}';

  late String itemSelfTypeParams = fieldTypeParamsFor(itemType);

  @override
  String get fieldTypeParams {
    if (itemName == 'Object') {
      var objectTypeParam = ', ${parent.prefixedType(itemType)}';
      return '${super.fieldTypeParams}, ObjectCopyWith<\$R$objectTypeParam$objectTypeParam>${itemTypeNullable ? '?' : ''}';
    }

    return '${super.fieldTypeParams}, ${itemName}CopyWith<\$R$itemTypeParam$itemTypeParam$itemSelfTypeParams>${itemTypeNullable ? '?' : ''}';
  }

  @override
  String get invocation {
    String itemInvocation;
    if (itemName == 'Object') {
      itemInvocation = '(v, t) => ObjectCopyWith(v, \$identity, t)';
    } else {
      var isBounded = itemType is TypeParameterType;
      var nullMod = itemTypeNullable ? '?' : '';

      itemInvocation = 'v$nullMod.copyWith';

      if (isBounded) {
        itemInvocation =
            '($itemInvocation as ${itemName}CopyWith<$itemName$itemTypeParam$itemTypeParam$itemSelfTypeParams>$nullMod)$nullMod';
      }

      itemInvocation = '(v, t) => $itemInvocation.\$chain(t)';
    }

    var result =
        '${name}CopyWith(\$value.${a.name ?? ''}${a.type.isNullable ? '!' : ''}, $itemInvocation, $invocationThen)';
    if (a.type.isNullable) {
      result = '\$value.${a.name ?? ''} != null ? $result : null';
    }
    return result;
  }
}

/// Returns the type to generate copyWith for.
///
/// For extension types that implement their representation type, e.g.
/// `extension type Items(List<Item> v) implements List<Item>`, this is the
/// implemented representation type (`List<Item>`). Otherwise returns [type].
DartType _copyTypeOf(DartType type) {
  if (type is! InterfaceType || type.element is! ExtensionTypeElement) {
    return type;
  }
  var representation = type.extensionTypeErasure.element;
  return type.allSupertypes.firstWhereOrNull(
        (t) => t.element == representation,
      ) ??
      type;
}
