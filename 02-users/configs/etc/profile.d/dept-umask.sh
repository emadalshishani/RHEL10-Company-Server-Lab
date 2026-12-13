case " $(id -Gn) " in
  *" dev "*|*" ops "*|*" hr "*) umask 002 ;;
esac
